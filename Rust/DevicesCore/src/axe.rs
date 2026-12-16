use crate::{Result, command_output};
use std::io::{self, Read};
use std::os::{fd::OwnedFd, unix::net::UnixStream};
use std::process::{Command, Output, Stdio};
use std::thread;
use std::time::{Duration, Instant};

pub(super) fn run(
    executable: &str,
    arguments: &[String],
    input_bytes: Option<usize>,
) -> Result<Vec<u8>> {
    let (operation, timeout) = match arguments.first().map(String::as_str) {
        Some("button") => ("button", Duration::from_secs(5)),
        Some("tap") => ("tap", Duration::from_secs(5)),
        Some("swipe") => ("swipe", Duration::from_secs(5)),
        Some("describe-ui") => ("describe-ui", Duration::from_secs(10)),
        Some("type") => {
            let extra_ms = input_bytes
                .unwrap_or_default()
                .saturating_mul(6)
                .min(20_000);
            ("type", Duration::from_millis(10_000 + extra_ms as u64))
        }
        _ => ("command", Duration::from_secs(5)),
    };
    run_with_timeout(executable, arguments, operation, timeout)
}

fn capture() -> io::Result<(UnixStream, Stdio)> {
    // Nonblocking reads let us stop even if a descendant inherits a writer.
    let (reader, writer) = UnixStream::pair()?;
    reader.set_nonblocking(true)?;
    Ok((reader, Stdio::from(OwnedFd::from(writer))))
}

fn read_available(
    reader: &mut Option<UnixStream>,
    buffer: &mut [u8],
    output: &mut Vec<u8>,
) -> io::Result<bool> {
    let Some(stream) = reader else {
        return Ok(false);
    };
    match stream.read(buffer) {
        Ok(0) => {
            *reader = None;
            Ok(true)
        }
        Ok(length) => {
            output.extend_from_slice(&buffer[..length]);
            Ok(true)
        }
        Err(error)
            if matches!(
                error.kind(),
                io::ErrorKind::WouldBlock | io::ErrorKind::Interrupted
            ) =>
        {
            Ok(false)
        }
        Err(error) => Err(error),
    }
}

fn run_with_timeout(
    executable: &str,
    arguments: &[String],
    operation: &str,
    timeout: Duration,
) -> Result<Vec<u8>> {
    let process_error = |error| format!("{executable}: {error}");
    let (stdout, stdout_writer) = capture().map_err(process_error)?;
    let (stderr, stderr_writer) = capture().map_err(process_error)?;
    let mut child = Command::new(executable)
        .args(arguments)
        .stdin(Stdio::null())
        .stdout(stdout_writer)
        .stderr(stderr_writer)
        .spawn()
        .map_err(process_error)?;
    let deadline = Instant::now() + timeout;
    let mut stdout_reader = Some(stdout);
    let mut stderr_reader = Some(stderr);
    let mut stdout = Vec::new();
    let mut stderr = Vec::new();
    let mut buffer = [0; 16 * 1024];
    let mut status = None;
    let result = (|| {
        loop {
            if status.is_none() {
                status = child.try_wait().map_err(process_error)?;
            }
            if let Some(status) = status
                && stdout_reader.is_none()
                && stderr_reader.is_none()
            {
                return command_output(
                    executable,
                    Output {
                        status,
                        stdout,
                        stderr,
                    },
                );
            }
            let remaining = deadline.saturating_duration_since(Instant::now());
            if remaining.is_zero() {
                return Err(format!(
                    "AXe {operation} timed out after {} seconds. Check that the simulator is responsive before trying again.",
                    timeout.as_secs_f64()
                ));
            }
            let read_stdout = read_available(&mut stdout_reader, &mut buffer, &mut stdout)
                .map_err(process_error)?;
            let read_stderr = read_available(&mut stderr_reader, &mut buffer, &mut stderr)
                .map_err(process_error)?;
            if !read_stdout && !read_stderr {
                thread::sleep(remaining.min(Duration::from_millis(2)));
            }
        }
    })();
    if status.is_none() {
        // Only signal the child owned by this invocation. Do not wait on inherited writers.
        let _ = child.kill();
        let _ = child.wait();
    }
    result
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{Action, Device, Job, Member, Outcome, Platform, args, device_lock, execute_job};
    use std::fs;
    use std::os::unix::fs::PermissionsExt;
    use std::path::PathBuf;

    #[test]
    fn times_out_when_the_child_closes_output_and_stalls() {
        let start = Instant::now();
        let error = run_with_timeout(
            "/bin/sh",
            &args(&["-c", "exec 1>&- 2>&-; exec /bin/sleep 5", "private input"]),
            "type",
            Duration::from_millis(50),
        )
        .unwrap_err();
        assert!(error.starts_with("AXe type timed out"));
        assert!(!error.contains("private input"));
        assert!(start.elapsed() < Duration::from_secs(2));
        assert_eq!(
            run_with_timeout(
                "/bin/sh",
                &args(&["-c", "printf recovered"]),
                "tap",
                Duration::from_secs(2),
            ),
            Ok(b"recovered".to_vec())
        );
    }

    #[test]
    fn times_out_with_inherited_output_and_spares_other_children() {
        let mut other = Command::new("/bin/sleep").arg("5").spawn().unwrap();
        let start = Instant::now();
        let result = run_with_timeout(
            "/bin/sh",
            &args(&["-c", "/bin/sleep 3 & exit"]),
            "describe-ui",
            Duration::from_millis(100),
        );
        let other_running = other.try_wait().unwrap().is_none();
        if other_running {
            other.kill().unwrap();
            other.wait().unwrap();
        }
        assert!(result.unwrap_err().starts_with("AXe describe-ui timed out"));
        assert!(start.elapsed() < Duration::from_secs(2));
        assert!(other_running);
    }

    #[test]
    fn captures_large_concurrent_output_and_keeps_exit_diagnostics() {
        let output = run_with_timeout(
            "/bin/sh",
            &args(&[
                "-c",
                "/bin/dd if=/dev/zero bs=65536 count=32 2>/dev/null & \
                 /bin/dd if=/dev/zero bs=65536 count=32 >&2 2>/dev/null & wait",
            ]),
            "describe-ui",
            Duration::from_secs(10),
        )
        .unwrap();
        assert_eq!(output, vec![0; 2 * 1024 * 1024]);
        let result = run_with_timeout(
            "/bin/sh",
            &args(&["-c", "printf 'stdout'; printf ' stderr\n' >&2; exit 2"]),
            "tap",
            Duration::from_secs(2),
        );
        assert_eq!(result, Err("stderr".to_string()));
    }

    #[test]
    fn simulator_job_reaps_axe_and_releases_its_device_lock() {
        let temp = Command::new("/usr/bin/mktemp").arg("-d").output().unwrap();
        assert!(temp.status.success());
        let directory = PathBuf::from(String::from_utf8(temp.stdout).unwrap().trim());
        let fake = directory.join("custom-executable");
        let pid_file = directory.join("pid");
        fs::write(
            &fake,
            "#!/bin/sh\ncase \"$1\" in\nbutton) echo \"$$\" > \"${0%/*}/pid\"; exec /bin/sleep 20;;\nesac\n",
        )
        .unwrap();
        fs::set_permissions(&fake, fs::Permissions::from_mode(0o700)).unwrap();
        let job = |action| Job {
            member: Member {
                id: "simulator:test-axe-timeout".into(),
                name: "Test".into(),
            },
            device: Some(Device {
                identifier: "test-axe-timeout".into(),
                name: "Test".into(),
                platform: Platform::Simulator,
                state: "Booted".into(),
                is_ready: true,
            }),
            action,
        };
        let first = job(Action::Home {});
        let lock = device_lock(first.member.id.clone());
        let executable = fake.to_str();
        let receipt = execute_job(first, None, executable, Instant::now());
        assert!(lock.try_lock().is_ok());
        let retry = execute_job(
            job(Action::Tap { x: 1, y: 2 }),
            None,
            executable,
            Instant::now(),
        );
        let pid = fs::read_to_string(pid_file);
        fs::remove_dir_all(directory).unwrap();
        assert!(
            matches!(receipt.outcome, Outcome::Failed { reason } if reason.starts_with("AXe button timed out"))
        );
        assert!(matches!(retry.outcome, Outcome::Completed {}));
        let child_exists = Command::new("/bin/kill")
            .args(["-0", pid.unwrap().trim()])
            .output()
            .unwrap()
            .status
            .success();
        assert!(!child_exists);
    }
}
