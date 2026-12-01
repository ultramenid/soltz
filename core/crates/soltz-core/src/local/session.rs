use crate::local::flatpak;
use crate::shell_integration;
use crate::terminal_output::{emit_closed, emit_output, SessionApp};
use portable_pty::{native_pty_system, CommandBuilder, PtySize};
use std::collections::HashMap;
use std::io::{Read, Write};
use std::path::PathBuf;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

pub struct LocalSession {
    pub input_tx: std::sync::mpsc::SyncSender<Vec<u8>>,
    pub master: SharedMaster,
    pub child: SharedChild,
    pub tempfiles: Vec<PathBuf>,
}

type SharedChild = Arc<Mutex<Box<dyn portable_pty::Child + Send + Sync>>>;
type SharedMaster = Arc<Mutex<Option<Box<dyn portable_pty::MasterPty + Send>>>>;

const EXIT_REAP_WAIT: Duration = Duration::from_secs(2);

// The pty can hit EOF just before the child is reaped; an unknown status counts
// as unclean so the tab stays open with whatever the shell printed.
/// How many times the reader asks again for output that is not there yet, before it sleeps until there is some.
/// macOS hands a pty's output over a kilobyte a read. A reader that slept between kilobytes was woken for each,
/// and took 160 MB/s; asked again at once, the next is there within microseconds, and it takes 270.
#[cfg(target_os = "macos")]
const READ_RETRIES: u32 = 100;
/// The kilobyte macOS hands over a read: a read that long has more behind it.
#[cfg(target_os = "macos")]
const PTY_READ: usize = 1024;

/// Makes the pty not block, and returns a descriptor of its own to wait on: the reader and the writer share
/// the pty's one open file, so neither blocks in it any more, and both wait here instead (`wait_for`). Not the
/// master's own descriptor: `close` drops that under the threads, and its number can be another file's by then.
#[cfg(target_os = "macos")]
fn unblock(master: &dyn portable_pty::MasterPty) -> Option<Arc<std::os::fd::OwnedFd>> {
    use std::os::fd::{FromRawFd, OwnedFd};
    let fd = master.as_raw_fd()?;
    let own = unsafe { libc::dup(fd) };
    if own < 0 {
        return None;
    }
    let own = unsafe { OwnedFd::from_raw_fd(own) };
    let flags = unsafe { libc::fcntl(fd, libc::F_GETFL) };
    if flags < 0 || unsafe { libc::fcntl(fd, libc::F_SETFL, flags | libc::O_NONBLOCK) } < 0 {
        return None;
    }
    Some(Arc::new(own))
}

/// Sleeps until the pty can be read (`POLLIN`) or written (`POLLOUT`), or `timeout_ms` is over (-1: never).
/// A hang-up or an error ends the sleep too: the read or the write that follows says which.
#[cfg(target_os = "macos")]
fn wait_for(fd: &std::os::fd::OwnedFd, events: libc::c_short, timeout_ms: i32) {
    use std::os::fd::AsRawFd;
    let mut poll = libc::pollfd { fd: fd.as_raw_fd(), events, revents: 0 };
    unsafe { libc::poll(&mut poll, 1, timeout_ms) };
}

/// `write_all` for a pty that may not block: a full pty (a large paste) is waited for with `wait`, not an error.
fn write_whole(writer: &mut dyn Write, mut data: &[u8], wait: impl Fn()) -> std::io::Result<()> {
    use std::io::ErrorKind;
    while !data.is_empty() {
        match writer.write(data) {
            Ok(0) => return Err(ErrorKind::WriteZero.into()),
            Ok(n) => data = &data[n..],
            Err(e) if e.kind() == ErrorKind::WouldBlock => wait(),
            Err(e) if e.kind() == ErrorKind::Interrupted => {}
            Err(e) => return Err(e),
        }
    }
    Ok(())
}

pub(crate) fn exited_cleanly(child: &SharedChild, wait: Duration) -> bool {
    let deadline = Instant::now() + wait;
    loop {
        match child.lock().unwrap().try_wait() {
            Ok(Some(status)) => return status.success(),
            Ok(None) if Instant::now() < deadline => {}
            _ => return false,
        }
        std::thread::sleep(Duration::from_millis(25));
    }
}

// ConPTY keeps the output pipe open after the shell exits, so the reader never
// sees EOF until the pseudoconsole is closed by dropping the master.
#[cfg(windows)]
fn close_console_on_exit(child: &SharedChild, master: SharedMaster) {
    use std::os::windows::io::{AsRawHandle, BorrowedHandle};
    use windows_sys::Win32::System::Threading::{WaitForSingleObject, INFINITE};
    let Some(raw) = child.lock().unwrap().as_raw_handle() else {
        return;
    };
    let Ok(process) = unsafe { BorrowedHandle::borrow_raw(raw) }.try_clone_to_owned() else {
        return;
    };
    std::thread::spawn(move || {
        unsafe { WaitForSingleObject(process.as_raw_handle() as _, INFINITE) };
        master.lock().unwrap().take();
    });
}

/// A directory that has since been removed would fail the spawn outright;
/// starting in the default one beats not starting at all.
fn existing(cwd: Option<String>) -> Option<String> {
    cwd.filter(|d| std::path::Path::new(d).is_dir())
}

/// A pty and a shell on it, started by the app itself.
fn spawn_here(
    program: &str,
    args: &[String],
    env: &[(String, String)],
    cwd: Option<String>,
    size: PtySize,
) -> Result<(Box<dyn portable_pty::MasterPty + Send>, Box<dyn portable_pty::Child + Send + Sync>), String> {
    let pair = native_pty_system()
        .openpty(size)
        .map_err(|e| format!("Failed to open PTY: {e}"))?;
    let cmd = if flatpak::spawns_on_host() {
        flatpak::host_command(program, args, env, cwd.as_deref())
    } else {
        let mut c = CommandBuilder::new(program);
        c.args(args);
        for (k, v) in env {
            c.env(k, v);
        }
        if let Some(dir) = existing(cwd) {
            c.cwd(dir);
        }
        c
    };
    let child = pair
        .slave
        .spawn_command(cmd)
        .map_err(|e| format!("Failed to spawn shell: {e}"))?;
    // The slave is dropped here, in the parent, so EOF propagates when the child exits.
    Ok((pair.master, child))
}

pub struct LocalSessionManager {
    sessions: Arc<Mutex<HashMap<String, LocalSession>>>,
}

/// Boot the default WSL distro before attaching so an interactive session doesn't
/// race its cold start. Runs hidden (no console window) and ignores failures and hangs.
#[cfg(windows)]
async fn prewarm_wsl(wsl_path: &str) {
    use crate::commands::{win_proc, wsl};
    let mut cmd = tokio::process::Command::new(wsl_path);
    cmd.args(["--", "true"]);
    win_proc::prevent_visible_child_window(&mut cmd);
    wsl::output_within(cmd, wsl::BOOT_TIMEOUT).await;
}

impl LocalSessionManager {
    pub fn new() -> Self {
        Self {
            sessions: Arc::new(Mutex::new(HashMap::new())),
        }
    }

    pub async fn spawn(
        &self,
        app: impl SessionApp,
        session_id: String,
        cols: u16,
        rows: u16,
        shell: Option<String>,
        cwd: Option<String>,
        shell_integration_enabled: bool,
    ) -> Result<(), String> {
        let shell = shell.unwrap_or_else(|| {
            #[cfg(windows)]
            {
                std::env::var("COMSPEC").unwrap_or_else(|_| "cmd.exe".to_string())
            }
            #[cfg(not(windows))]
            {
                flatpak::spawns_on_host()
                    .then(flatpak::host_login_shell)
                    .flatten()
                    .or_else(|| std::env::var("SHELL").ok())
                    .unwrap_or_else(|| "/bin/bash".to_string())
            }
        });

        // A Stopped WSL distro cold-boots on its first invocation; the
        // interactive `</dev/tty` attach can race that boot and hang with a
        // blank terminal. Pre-warm the default distro with a throwaway command
        // (the equivalent of a manual `wsl -- true`) so the PTY session below
        // attaches to an already-running distro. Best-effort: a failure here is
        // surfaced by the real launch instead.
        #[cfg(windows)]
        {
            let is_wsl = std::path::Path::new(&shell)
                .file_stem()
                .and_then(|s| s.to_str())
                .map(|s| s.eq_ignore_ascii_case("wsl"))
                .unwrap_or(false);
            if is_wsl {
                prewarm_wsl(&shell).await;
            }
        }

        // Optional invisible OSC 7 injection via per-shell rcfile + custom
        // args. Falls back silently if the rcfile can't be written.
        let integration = if shell_integration_enabled {
            shell_integration::prepare_local(&shell, &session_id)
                .ok()
                .flatten()
        } else {
            None
        };

        let (program, args, mut env) = match integration {
            Some(ref info) => (info.program.clone(), info.args.clone(), info.env.clone()),
            None => (shell, Vec::new(), Vec::new()),
        };
        env.push(("TERM".into(), "xterm-256color".into()));

        let size = PtySize {
            rows,
            cols,
            pixel_width: 0,
            pixel_height: 0,
        };
        // Started by Soltz Shells where it is beside the app (`shells`), so what runs in the pane is not billed
        // to the app; with the app's whole environment, as a shell it starts itself has.
        #[cfg(target_os = "macos")]
        let helped = super::shells::running().map(|shells| {
            let mut whole: Vec<(String, String)> = std::env::vars_os()
                .filter_map(|(k, v)| Some((k.into_string().ok()?, v.into_string().ok()?)))
                .filter(|(k, _)| !env.iter().any(|(e, _)| e == k))
                .collect();
            whole.extend(env.iter().cloned());
            shells.spawn(&program, &args, whole, existing(cwd.clone()), size)
        });
        #[cfg(not(target_os = "macos"))]
        let helped = None;
        let (master, child) = match helped {
            Some(spawned) => spawned?,
            None => spawn_here(&program, &args, &env, cwd, size)?,
        };

        let mut reader = master
            .try_clone_reader()
            .map_err(|e| format!("Failed to clone PTY reader: {e}"))?;

        let mut writer = master
            .take_writer()
            .map_err(|e| format!("Failed to take PTY writer: {e}"))?;

        #[cfg(target_os = "macos")]
        let pty = unblock(&*master);
        let master = Arc::new(Mutex::new(Some(master)));
        let child = Arc::new(Mutex::new(child));
        #[cfg(windows)]
        close_console_on_exit(&child, Arc::clone(&master));

        let (input_tx, input_rx) = std::sync::mpsc::sync_channel::<Vec<u8>>(256);

        let session = LocalSession {
            input_tx,
            master,
            child: Arc::clone(&child),
            tempfiles: integration.map(|i| i.tempfiles).unwrap_or_default(),
        };
        self.sessions
            .lock()
            .unwrap()
            .insert(session_id.clone(), session);

        // The banner and first prompt arrive before the terminal has subscribed.
        app.terminal_outputs().gate(&session_id);
        let cached_stream = app.terminal_outputs().get(&session_id);
        let app_r = app.clone();
        let id_r = session_id;
        let child_r = child;
        let sessions_r = Arc::clone(&self.sessions);
        #[cfg(target_os = "macos")]
        let pty_r = pty.clone();
        std::thread::spawn(move || {
            let mut buf = vec![0u8; 32 * 1024];
            #[cfg(target_os = "macos")]
            let (mut misses, mut full) = (0, false);
            loop {
                match reader.read(&mut buf) {
                    // Nothing yet (the pty does not block, see `unblock`): asked again, then slept for. Asked again
                    // only after a full read, which is a stream: after a prompt, an echo or a spinner's frame the
                    // hundred reads found nothing, after every one of them.
                    #[cfg(target_os = "macos")]
                    Err(e) if matches!(e.kind(), std::io::ErrorKind::WouldBlock | std::io::ErrorKind::Interrupted) => {
                        misses += 1;
                        match &pty_r {
                            Some(pty) if !full || misses > READ_RETRIES => {
                                wait_for(pty, libc::POLLIN, -1);
                                misses = 0;
                            }
                            _ => std::hint::spin_loop(),
                        }
                    }
                    Ok(0) | Err(_) => {
                        let clean = exited_cleanly(&child_r, EXIT_REAP_WAIT);
                        // Drop the session entry and tempfiles on natural exit so the writer
                        // thread terminates and nothing leaks if the caller doesn't call close().
                        let removed = sessions_r.lock().unwrap().remove(&id_r);
                        if let Some(s) = removed {
                            shell_integration::cleanup(&s.tempfiles);
                        }
                        emit_closed(&app_r, &id_r, clean);
                        break;
                    }
                    Ok(n) => {
                        #[cfg(target_os = "macos")]
                        {
                            misses = 0;
                            full = n >= PTY_READ;
                        }
                        if let Some(ref stream) = cached_stream {
                            stream.output(&buf[..n]);
                        } else {
                            emit_output(&app_r, &id_r, &buf[..n]);
                        }
                    }
                }
            }
        });

        // Writer thread — channel input → PTY
        std::thread::spawn(move || {
            // A full pty is waited for a moment at a time: should the wake-up be missed, the write is tried again.
            let wait = || {
                #[cfg(target_os = "macos")]
                if let Some(pty) = &pty {
                    wait_for(pty, libc::POLLOUT, 20);
                }
            };
            while let Ok(data) = input_rx.recv() {
                if write_whole(&mut *writer, &data, wait).is_err() {
                    break;
                }
            }
        });

        Ok(())
    }

    pub async fn send_data(&self, id: &str, data: Vec<u8>) -> Result<(), String> {
        let tx = {
            let sessions = self.sessions.lock().unwrap();
            sessions.get(id).ok_or("Session not found")?.input_tx.clone()
        };
        tx.try_send(data).map_err(|e| format!("Send failed: {e}"))
    }

    pub async fn resize(&self, id: &str, cols: u16, rows: u16) -> Result<(), String> {
        let master = {
            let sessions = self.sessions.lock().unwrap();
            let session = sessions.get(id).ok_or("Session not found")?;
            Arc::clone(&session.master)
        };
        let guard = master.lock().unwrap();
        let Some(pty) = guard.as_ref() else {
            return Ok(());
        };
        pty.resize(PtySize {
            rows,
            cols,
            pixel_width: 0,
            pixel_height: 0,
        })
        .map_err(|e| e.to_string())
    }

    /// The leader of the job in front in `id`'s terminal: an agent or an editor
    /// the shell started, else the shell itself.
    #[cfg(unix)]
    pub fn foreground(&self, id: &str) -> Option<u32> {
        let sessions = self.sessions.lock().unwrap();
        let master = sessions.get(id)?.master.lock().unwrap();
        u32::try_from(master.as_ref()?.process_group_leader()?).ok()
    }

    pub async fn disconnect(&self, app: &impl SessionApp, id: &str) -> Result<(), String> {
        let removed = {
            let mut sessions = self.sessions.lock().unwrap();
            sessions.remove(id)
        };
        app.terminal_outputs().remove(id);
        if let Some(s) = removed {
            #[cfg(unix)]
            {
                let mut child = s.child.lock().unwrap();
                if let Some(pid) = child.process_id() {
                    // Signal the whole PTY session group so background children holding the slave
                    // PTY open don't keep the reader thread and SessionSink alive past disconnect.
                    unsafe {
                        libc::killpg(pid as libc::pid_t, libc::SIGHUP);
                    }
                }
                let _ = child.kill();
            }
            #[cfg(not(unix))]
            {
                let _ = s.child.lock().unwrap().kill();
            }
            shell_integration::cleanup(&s.tempfiles);
        }
        Ok(())
    }
}

#[cfg(all(test, unix))]
mod tests {
    use super::*;

    // The master is returned so it outlives the child: dropping it hangs the
    // pty up and the child dies of SIGHUP before running its script.
    fn spawn_sh(script: &str) -> (Box<dyn portable_pty::MasterPty + Send>, SharedChild) {
        let pair = native_pty_system()
            .openpty(PtySize::default())
            .expect("openpty");
        let mut cmd = CommandBuilder::new("sh");
        cmd.args(["-c", script]);
        let child = pair.slave.spawn_command(cmd).expect("spawn sh");
        (pair.master, Arc::new(Mutex::new(child)))
    }

    #[test]
    fn a_zero_exit_is_clean() {
        let (_master, child) = spawn_sh("exit 0");
        assert!(exited_cleanly(&child, Duration::from_secs(5)));
    }

    #[test]
    fn a_failing_shell_is_not_clean() {
        let (_master, child) = spawn_sh("exit 3");
        assert!(!exited_cleanly(&child, Duration::from_secs(5)));
    }

    #[test]
    fn a_child_still_running_when_the_wait_ends_is_not_clean() {
        let (_master, child) = spawn_sh("sleep 5");
        assert!(!exited_cleanly(&child, Duration::from_millis(100)));
        let _ = child.lock().unwrap().kill();
    }
}
