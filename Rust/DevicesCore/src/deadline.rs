use crate::{Result, command_output};
use std::io::{self, Read};
use std::os::{fd::OwnedFd, unix::net::UnixStream};
use std::process::{Command, Output, Stdio};
use std::thread;
use std::time::{Duration, Instant};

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

pub(super) fn run_with_timeout(
    mut command: Command,
    operation: &str,
    timeout: Duration,
) -> Result<Vec<u8>> {
    let name = command.get_program().to_string_lossy().into_owned();
    let executable = name.as_str();
    let process_error = |error| format!("{executable}: {error}");
    let (stdout, stdout_writer) = capture().map_err(process_error)?;
    let (stderr, stderr_writer) = capture().map_err(process_error)?;
    let mut child = command
        .stdin(Stdio::null())
        .stdout(stdout_writer)
        .stderr(stderr_writer)
        .spawn()
        .map_err(process_error)?;
    drop(command);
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
                    "{operation} timed out after {} seconds. Check that the device is responsive before trying again.",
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
    use crate::args;

    fn run_with_timeout(
        executable: &str,
        arguments: &[String],
        operation: &str,
        timeout: Duration,
    ) -> Result<Vec<u8>> {
        let mut command = Command::new(executable);
        command.args(arguments);
        super::run_with_timeout(command, operation, timeout)
    }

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
        assert!(error.starts_with("type timed out"));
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
        assert!(result.unwrap_err().starts_with("describe-ui timed out"));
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
}
