use serde::{Deserialize, Serialize};
use std::fs::OpenOptions;
use std::os::unix::{fs::OpenOptionsExt, process::CommandExt};
use std::process::{Command, Output, Stdio};
use std::sync::{Arc, Mutex, OnceLock, Weak};
use std::{
    collections::{HashMap, HashSet},
    thread,
    time::{Duration, Instant},
};

type Result<T> = std::result::Result<T, String>;

mod axe;

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
enum Request {
    Run {
        executable: String,
        arguments: Vec<String>,
    },
    Axe {
        executable: String,
        arguments: Vec<String>,
        #[serde(rename = "inputBytes")]
        input_bytes: Option<usize>,
    },
    Spawn {
        executable: String,
        arguments: Vec<String>,
        log: String,
        #[serde(rename = "avdHome")]
        avd_home: Option<String>,
    },
    Inventory {
        adb: Option<String>,
        simulators: HashSet<String>,
        emulators: HashMap<String, ManagedEmulator>,
        #[serde(rename = "reuseAndroidReadiness")]
        reuse_android_readiness: bool,
    },
    CreateGroup {
        name: String,
        members: Vec<Member>,
    },
    Execute {
        jobs: Vec<Job>,
        adb: Option<String>,
        axe: Option<String>,
    },
}

#[derive(Clone, Copy, Deserialize, Serialize)]
#[serde(rename_all = "lowercase")]
enum Platform {
    Simulator,
    Android,
}

#[derive(Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
struct Device {
    identifier: String,
    name: String,
    platform: Platform,
    state: String,
    is_ready: bool,
}

impl Device {
    fn id(&self) -> String {
        let platform = match self.platform {
            Platform::Simulator => "simulator",
            Platform::Android => "android",
        };
        format!("{platform}:{}", self.identifier)
    }
}

#[derive(Deserialize, Serialize)]
struct Member {
    id: String,
    name: String,
}

#[derive(Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
struct Job {
    member: Member,
    device: Option<Device>,
    action: Action,
}

#[derive(Deserialize, Serialize)]
#[serde(rename_all = "camelCase", rename_all_fields = "camelCase")]
enum Action {
    Home {},
    Appearance {
        dark: bool,
    },
    Tap {
        x: u32,
        y: u32,
    },
    Swipe {
        x: u32,
        y: u32,
        end_x: u32,
        end_y: u32,
    },
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
enum Outcome {
    Completed {},
    Unavailable { reason: String },
    Failed { reason: String },
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct Receipt {
    member: Member,
    outcome: Outcome,
    started_after_ms: Option<f64>,
    finished_after_ms: Option<f64>,
}

struct PreparedOperation {
    program: Program,
    arguments: Vec<String>,
}

enum Program {
    Axe(String),
    Other(String),
}

impl PreparedOperation {
    fn new(job: &Job, adb: Option<&str>, axe: Option<&str>) -> Result<Self> {
        let device = job
            .device
            .as_ref()
            .ok_or("Device is not in the inventory.")?;
        if device.id() != job.member.id
            || (matches!(device.platform, Platform::Android) && device.name != job.member.name)
        {
            return Err("The device at this address has changed.".into());
        }
        if !device.is_ready {
            return Err(format!("Device is not ready ({0}).", device.state));
        }
        let (program, arguments) = match (&job.action, device.platform) {
            (Action::Appearance { dark }, Platform::Simulator) => (
                Program::Other("/usr/bin/xcrun".into()),
                args(&[
                    "simctl",
                    "ui",
                    &device.identifier,
                    "appearance",
                    if *dark { "dark" } else { "light" },
                ]),
            ),
            (action, Platform::Simulator) => {
                let mut arguments = match action {
                    Action::Home {} => args(&["button", "home"]),
                    Action::Tap { x, y } => {
                        args(&["tap", "-x", &x.to_string(), "-y", &y.to_string()])
                    }
                    Action::Swipe { x, y, end_x, end_y } => args(&[
                        "swipe",
                        "--start-x",
                        &x.to_string(),
                        "--start-y",
                        &y.to_string(),
                        "--end-x",
                        &end_x.to_string(),
                        "--end-y",
                        &end_y.to_string(),
                    ]),
                    Action::Appearance { .. } => unreachable!(),
                };
                arguments.extend(args(&["--udid", &device.identifier]));
                (
                    Program::Axe(axe.ok_or("AXe is required for simulator input.")?.into()),
                    arguments,
                )
            }
            (action, Platform::Android) => {
                let mut arguments = args(&["-s", &device.identifier, "shell"]);
                let shell = match action {
                    Action::Home {} => args(&["input", "keyevent", "KEYCODE_HOME"]),
                    Action::Appearance { dark } => {
                        args(&["cmd", "uimode", "night", if *dark { "yes" } else { "no" }])
                    }
                    Action::Tap { x, y } => args(&["input", "tap", &x.to_string(), &y.to_string()]),
                    Action::Swipe { x, y, end_x, end_y } => args(&[
                        "input",
                        "swipe",
                        &x.to_string(),
                        &y.to_string(),
                        &end_x.to_string(),
                        &end_y.to_string(),
                    ]),
                };
                arguments.extend(shell);
                (
                    Program::Other(adb.ok_or("adb is required for Android emulator input.")?.into()),
                    arguments,
                )
            }
        };
        Ok(Self { program, arguments })
    }

    fn execute(self) -> Outcome {
        let result = match &self.program {
            Program::Axe(executable) => axe::run(executable, &self.arguments, None),
            Program::Other(executable) => run(executable, &self.arguments),
        };
        match result {
            Ok(_) => Outcome::Completed {},
            Err(reason) => Outcome::Failed { reason },
        }
    }
}

fn unique_members<'a>(members: impl Iterator<Item = &'a Member>) -> Result<()> {
    let mut identities = HashSet::new();
    for member in members {
        if member.id.is_empty() || !identities.insert(&member.id) {
            return Err("Device identities in a group must be non-empty and unique.".into());
        }
    }
    Ok(())
}

fn execute_jobs(jobs: Vec<Job>, adb: Option<&str>, axe: Option<&str>) -> Result<Vec<Receipt>> {
    unique_members(jobs.iter().map(|job| &job.member))?;
    if jobs.is_empty() {
        return Err("Select at least one device.".into());
    }
    let origin = Instant::now();
    if jobs.len() == 1 {
        let job = jobs.into_iter().next().unwrap();
        return Ok(vec![execute_job(job, adb, axe, origin)]);
    }

    let start = Mutex::new(());
    thread::scope(|scope| {
        let release = start.lock().unwrap();
        let workers = jobs
            .into_iter()
            .map(|job| {
                let start = &start;
                scope.spawn(move || {
                    drop(start.lock().unwrap());
                    execute_job(job, adb, axe, origin)
                })
            })
            .collect::<Vec<_>>();
        drop(release);
        workers
            .into_iter()
            .map(|worker| {
                worker
                    .join()
                    .map_err(|_| "A device worker stopped unexpectedly.".into())
            })
            .collect()
    })
}

fn execute_job(job: Job, adb: Option<&str>, axe: Option<&str>, origin: Instant) -> Receipt {
    let (outcome, started_after_ms, finished_after_ms) =
        match PreparedOperation::new(&job, adb, axe) {
            Ok(operation) => {
                let target = device_lock(job.member.id.clone());
                let _guard = target.lock().unwrap_or_else(|error| error.into_inner());
                let started = origin.elapsed().as_secs_f64() * 1000.0;
                let outcome = operation.execute();
                (
                    outcome,
                    Some(started),
                    Some(origin.elapsed().as_secs_f64() * 1000.0),
                )
            }
            Err(reason) => (Outcome::Unavailable { reason }, None, None),
        };
    Receipt {
        member: job.member,
        outcome,
        started_after_ms,
        finished_after_ms,
    }
}

fn device_lock(id: String) -> Arc<Mutex<()>> {
    type Locks = HashMap<String, Weak<Mutex<()>>>;
    static LOCKS: OnceLock<Mutex<Locks>> = OnceLock::new();
    let mut locks = LOCKS
        .get_or_init(Mutex::default)
        .lock()
        .unwrap_or_else(|error| error.into_inner());
    if let Some(lock) = locks.get(&id).and_then(Weak::upgrade) {
        return lock;
    }
    locks.retain(|_, lock| lock.strong_count() != 0);
    let lock = Arc::new(Mutex::new(()));
    locks.insert(id, Arc::downgrade(&lock));
    lock
}

fn args(values: &[&str]) -> Vec<String> {
    values.iter().map(|value| (*value).into()).collect()
}

// Xcode 27 ships simctl as a Bash launcher. Run the selected script with its
// declared interpreter, preserving its framework version and first-launch checks.
fn simctl_script() -> Option<String> {
    use std::io::Read;

    let found = Command::new("/usr/bin/xcrun")
        .args(["--find", "simctl"])
        .output()
        .ok()?;
    if !found.status.success() {
        return None;
    }
    let path = String::from_utf8(found.stdout).ok()?.trim_end().to_string();
    if !path.starts_with('/') || !path.ends_with("/usr/bin/simctl") {
        return None;
    }
    let mut header = [0; 12];
    std::fs::File::open(&path)
        .ok()?
        .read_exact(&mut header)
        .ok()?;
    (header == *b"#!/bin/bash\n").then_some(path)
}

fn run(executable: &str, arguments: &[String]) -> Result<Vec<u8>> {
    let mut command = if executable == "/usr/bin/xcrun"
        && arguments.first().is_some_and(|arg| arg == "simctl")
        && let Some(script) = simctl_script()
    {
        let mut command = Command::new("/bin/bash");
        command.arg(script).args(&arguments[1..]);
        command
    } else {
        let mut command = Command::new(executable);
        command.args(arguments);
        command
    };
    let output = command
        .stdin(Stdio::null())
        .output()
        .map_err(|error| format!("{executable}: {error}"))?;
    command_output(executable, output)
}

fn command_output(executable: &str, output: Output) -> Result<Vec<u8>> {
    if output.status.success() {
        return Ok(output.stdout);
    }
    let diagnostic = if output.stderr.is_empty() {
        &output.stdout
    } else {
        &output.stderr
    };
    let message = String::from_utf8_lossy(diagnostic);
    if message.trim().is_empty() {
        Err(format!("{executable} exited with {}.", output.status))
    } else {
        Err(message.trim().into())
    }
}

fn list_simulators(managed: &HashSet<String>) -> Result<Vec<Device>> {
    if managed.is_empty() {
        return Ok(Vec::new());
    }
    #[derive(Deserialize)]
    struct Simulators {
        devices: std::collections::BTreeMap<String, Vec<Simulator>>,
    }
    #[derive(Deserialize)]
    #[serde(rename_all = "camelCase")]
    struct Simulator {
        udid: String,
        name: String,
        state: String,
        is_available: bool,
    }
    let output = run(
        "/usr/bin/xcrun",
        &args(&["simctl", "list", "devices", "available", "--json"]),
    )?;
    let inventory: Simulators =
        serde_json::from_slice(&output).map_err(|error| error.to_string())?;
    Ok(inventory
        .devices
        .into_iter()
        .filter(|(runtime, _)| runtime.starts_with("com.apple.CoreSimulator.SimRuntime.iOS-"))
        .flat_map(|(_, devices)| devices)
        .filter(|device| device.is_available && managed.contains(&device.udid))
        .map(|device| Device {
            identifier: device.udid,
            name: device.name,
            platform: Platform::Simulator,
            is_ready: device.state == "Booted",
            state: device.state,
        })
        .collect())
}

#[derive(Clone, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
struct ManagedEmulator {
    avd: String,
    pid: i32,
    start_seconds: u64,
    start_microseconds: u64,
}

struct AdbDevice<'a> {
    identifier: &'a str,
    owner: &'a ManagedEmulator,
    state: &'a str,
    transport: Option<u64>,
}

struct AndroidReadiness {
    adb: String,
    owner: ManagedEmulator,
    transport: u64,
    verified: Instant,
}

impl AndroidReadiness {
    fn matches(&self, adb: &str, device: &AdbDevice<'_>, now: Instant) -> bool {
        device.state == "device"
            && device.transport == Some(self.transport)
            && *device.owner == self.owner
            && adb == self.adb
            && now.duration_since(self.verified) < Duration::from_secs(10)
    }
}

#[cfg(test)]
mod android_readiness_tests {
    use super::{AdbDevice, AndroidReadiness, Duration, Instant, ManagedEmulator};

    #[test]
    fn readiness_is_only_reused_for_the_same_recent_online_transport() {
        let verified = Instant::now();
        let owner = ManagedEmulator {
            avd: "test-avd".into(),
            pid: 42,
            start_seconds: 100,
            start_microseconds: 0,
        };
        let ready = AndroidReadiness {
            adb: "/sdk/adb".into(),
            owner: owner.clone(),
            transport: 7,
            verified,
        };
        let mut device = AdbDevice {
            identifier: "emulator-5554",
            owner: &owner,
            state: "device",
            transport: Some(7),
        };
        assert!(ready.matches("/sdk/adb", &device, verified + Duration::from_secs(9)));
        assert!(!ready.matches("/sdk/adb", &device, verified + Duration::from_secs(10)));
        assert!(!ready.matches("/other/adb", &device, verified));
        device.state = "offline";
        assert!(!ready.matches("/sdk/adb", &device, verified));
        device.state = "device";
        device.transport = Some(8);
        assert!(!ready.matches("/sdk/adb", &device, verified));
        device.transport = None;
        assert!(!ready.matches("/sdk/adb", &device, verified));
        let replacement = ManagedEmulator {
            start_microseconds: 1,
            ..owner
        };
        assert!(!ready.matches(
            "/sdk/adb",
            &AdbDevice {
                identifier: "emulator-5554",
                owner: &replacement,
                state: "device",
                transport: Some(7)
            },
            verified
        ));
    }
}

fn list_android(
    adb: Option<&str>,
    managed: &HashMap<String, ManagedEmulator>,
    reuse_readiness: bool,
) -> Result<Vec<Device>> {
    static CACHE: OnceLock<Mutex<HashMap<String, AndroidReadiness>>> = OnceLock::new();
    let cache = reuse_readiness.then(|| CACHE.get_or_init(|| Mutex::new(HashMap::new())));
    let output = (|| {
        let adb = adb
            .ok_or("adb was not found. Install Android SDK Platform-Tools or set ANDROID_HOME.")?;
        let output = if managed.is_empty() {
            Vec::new()
        } else {
            run(adb, &args(&["devices", "-l"]))?
        };
        Ok::<_, String>((adb, output))
    })();
    let (adb, output) = match output {
        Ok(result) => result,
        Err(error) => {
            if let Some(mut cache) = cache.and_then(|cache| cache.lock().ok()) {
                cache.clear();
            }
            return Err(error);
        }
    };
    let output = String::from_utf8_lossy(&output);
    let entries: Vec<_> = output
        .lines()
        .filter_map(|line| {
            let mut fields = line.split_whitespace();
            let identifier = fields.next()?;
            let owner = managed.get(identifier)?;
            let state = match fields.next()? {
                "no" => "no permissions",
                state => state,
            };
            let transport = fields
                .find_map(|field| field.strip_prefix("transport_id:"))
                .and_then(|id| id.parse().ok());
            Some(AdbDevice {
                identifier,
                owner,
                state,
                transport,
            })
        })
        .collect();
    if let Some(mut cache) = cache.and_then(|cache| cache.lock().ok()) {
        let now = Instant::now();
        cache.retain(|serial, ready| {
            entries
                .iter()
                .any(|device| serial == device.identifier && ready.matches(adb, device, now))
        });
    }
    thread::scope(|scope| {
        let workers: Vec<_> = entries
            .into_iter()
            .map(|device| {
                let cached = cache
                    .and_then(|cache| cache.lock().ok())
                    .is_some_and(|cache| {
                        cache
                            .get(device.identifier)
                            .is_some_and(|ready| ready.matches(adb, &device, Instant::now()))
                    });
                scope.spawn(move || {
                    let is_ready = cached
                        || (device.state == "device"
                            && run(
                                adb,
                                &args(&[
                                    "-s",
                                    device.identifier,
                                    "shell",
                                    "getprop",
                                    "sys.boot_completed",
                                ]),
                            )
                            .is_ok_and(|output| String::from_utf8_lossy(&output).trim() == "1"));
                    if is_ready
                        && !cached
                        && let (Some(mut cache), Some(transport)) =
                            (cache.and_then(|cache| cache.lock().ok()), device.transport)
                    {
                        cache.insert(
                            device.identifier.into(),
                            AndroidReadiness {
                                adb: adb.into(),
                                owner: device.owner.clone(),
                                transport,
                                verified: Instant::now(),
                            },
                        );
                    }
                    Device {
                        identifier: device.identifier.into(),
                        name: device.owner.avd.clone(),
                        platform: Platform::Android,
                        state: if device.state == "device" && !is_ready {
                            "Booting"
                        } else {
                            device.state
                        }
                        .into(),
                        is_ready,
                    }
                })
            })
            .collect();
        workers
            .into_iter()
            .map(|worker| {
                worker
                    .join()
                    .map_err(|_| "ADB inventory worker stopped".to_string())
            })
            .collect()
    })
}

fn inventory(
    adb: Option<&str>,
    simulators: &HashSet<String>,
    emulators: &HashMap<String, ManagedEmulator>,
    reuse_android_readiness: bool,
) -> Result<Vec<u8>> {
    #[derive(Serialize)]
    struct Inventory {
        devices: Vec<Device>,
        issues: Vec<String>,
    }
    let mut inventory = Inventory {
        devices: Vec::new(),
        issues: Vec::new(),
    };
    thread::scope(|scope| {
        let ios = scope.spawn(|| list_simulators(simulators));
        let android = list_android(adb, emulators, reuse_android_readiness);
        for (tool, result) in [
            (
                "simctl",
                ios.join()
                    .map_err(|_| "Inventory worker stopped".to_string())?,
            ),
            ("adb", android),
        ] {
            match result {
                Ok(devices) => inventory.devices.extend(devices),
                Err(message) => inventory.issues.push(format!("{tool}: {message}")),
            }
        }
        encode(inventory)
    })
}

fn encode(value: impl Serialize) -> Result<Vec<u8>> {
    serde_json::to_vec(&value).map_err(|error| error.to_string())
}

fn dispatch(request: &[u8]) -> Result<Vec<u8>> {
    let request = serde_json::from_slice(request).map_err(|error| error.to_string())?;
    match request {
        Request::Run {
            executable,
            arguments,
        } => run(&executable, &arguments),
        Request::Axe {
            executable,
            arguments,
            input_bytes,
        } => axe::run(&executable, &arguments, input_bytes),
        Request::Spawn {
            executable,
            arguments,
            log,
            avd_home,
        } => {
            let output = OpenOptions::new()
                .create(true)
                .truncate(true)
                .write(true)
                .mode(0o600)
                .open(log)
                .map_err(|error| error.to_string())?;
            let stderr = output.try_clone().map_err(|error| error.to_string())?;
            let mut command = Command::new(executable);
            if let Some(home) = avd_home {
                command.env("ANDROID_AVD_HOME", home);
            }
            let child = command
                .args(arguments)
                .process_group(0)
                .stdin(Stdio::null())
                .stdout(output)
                .stderr(stderr)
                .spawn()
                .map_err(|error| error.to_string())?;
            encode(child.id())
        }
        Request::Inventory {
            adb,
            simulators,
            emulators,
            reuse_android_readiness,
        } => inventory(
            adb.as_deref(),
            &simulators,
            &emulators,
            reuse_android_readiness,
        ),
        Request::CreateGroup { name, members } => {
            #[derive(Serialize)]
            struct Group<'a> {
                name: &'a str,
                members: Vec<Member>,
            }
            unique_members(members.iter())?;
            let name = name.trim();
            if name.is_empty() || members.len() < 2 {
                return Err("Enter a group name and select at least two devices.".into());
            }
            encode(Group { name, members })
        }
        Request::Execute { jobs, adb, axe } => {
            encode(execute_jobs(jobs, adb.as_deref(), axe.as_deref())?)
        }
    }
}

#[repr(C)]
pub struct DevicesBuffer {
    data: *mut u8,
    length: usize,
    failed: i32,
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn devices_core_call(request: *const u8, length: usize) -> DevicesBuffer {
    let result = std::panic::catch_unwind(|| {
        if request.is_null() {
            return Err("Missing request.".to_string());
        }
        // Swift owns these bytes for the duration of this call.
        dispatch(unsafe { std::slice::from_raw_parts(request, length) })
    })
    .unwrap_or_else(|_| Err("The Rust device core stopped unexpectedly.".into()));
    let (bytes, failed) = match result {
        Ok(bytes) => (bytes, 0),
        Err(error) => (error.into_bytes(), 1),
    };
    let mut bytes = bytes.into_boxed_slice();
    let buffer = DevicesBuffer {
        data: bytes.as_mut_ptr(),
        length: bytes.len(),
        failed,
    };
    std::mem::forget(bytes);
    buffer
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn devices_core_free(buffer: DevicesBuffer) {
    if !buffer.data.is_null() {
        let slice = std::ptr::slice_from_raw_parts_mut(buffer.data, buffer.length);
        // The length and pointer come from the boxed slice in devices_core_call.
        drop(unsafe { Box::from_raw(slice) });
    }
}
