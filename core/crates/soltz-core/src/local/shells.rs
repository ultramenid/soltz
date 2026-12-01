// SPDX-License-Identifier: AGPL-3.0-only
//! Local shells started by a helper of their own, "Soltz Shells" (`Contents/Helpers`). macOS bills a process's
//! energy to the app it was started from, its coalition: an agent or a build in a pane was the app's own in the
//! battery menu ("Using Significant Energy"), at ten times what the app spent itself. launchd starts the helper in
//! a coalition of its own; it opens each pty and starts each shell as the app did (portable-pty), hands the pty
//! back, and says when the shell exits. The app reads and writes the pty as before. Rex's shells live under its
//! Rex Server the same way.
//!
//! The helper is the app's only: launched with a socket in a fresh folder of mode 700 that the app listens on, it
//! is accepted once, from this user, and the socket is gone after. Without the helper (a test binary, the demo),
//! the app starts its shells itself, as before.

use portable_pty::{native_pty_system, Child, ChildKiller, CommandBuilder, ExitStatus, MasterPty, PtySize};
use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use std::io::{self, Read, Write};
use std::os::fd::{AsRawFd, FromRawFd, OwnedFd, RawFd};
use std::os::unix::net::{UnixListener, UnixStream};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{mpsc, Arc, Condvar, Mutex};
use std::time::{Duration, Instant};

/// What the app asks the helper: a shell, as `LocalSessionManager::spawn` would start it. The whole environment
/// is the app's: the helper's own is launchd's.
#[derive(Serialize, Deserialize)]
struct Request {
    id: u64,
    program: String,
    args: Vec<String>,
    env: Vec<(String, String)>,
    cwd: Option<String>,
    rows: u16,
    cols: u16,
}

// What the helper answers, four words a message: what, the request's id, and two values.
const SPAWNED: u64 = 1; // the pty's master is passed with it; the shell's pid
const FAILED: u64 = 2;
const EXITED: u64 = 3; // exit code, and 1 for a clean exit
const WORDS: usize = 4;
const LARGEST_REQUEST: usize = 4 << 20;

fn send(socket: &UnixStream, words: [u64; WORDS], pass: Option<RawFd>) -> io::Result<()> {
    let mut bytes = [0u8; WORDS * 8];
    for (i, w) in words.iter().enumerate() {
        bytes[i * 8..i * 8 + 8].copy_from_slice(&w.to_le_bytes());
    }
    let mut iov = libc::iovec { iov_base: bytes.as_mut_ptr().cast(), iov_len: bytes.len() };
    let mut control = [0u32; 16]; // aligned as a cmsghdr is
    let mut msg: libc::msghdr = unsafe { std::mem::zeroed() };
    msg.msg_iov = &mut iov;
    msg.msg_iovlen = 1;
    if let Some(fd) = pass {
        unsafe {
            msg.msg_control = control.as_mut_ptr().cast();
            msg.msg_controllen = libc::CMSG_SPACE(std::mem::size_of::<RawFd>() as u32) as _;
            let header = libc::CMSG_FIRSTHDR(&msg);
            (*header).cmsg_level = libc::SOL_SOCKET;
            (*header).cmsg_type = libc::SCM_RIGHTS;
            (*header).cmsg_len = libc::CMSG_LEN(std::mem::size_of::<RawFd>() as u32) as _;
            std::ptr::write_unaligned(libc::CMSG_DATA(header).cast::<RawFd>(), fd);
        }
    }
    // A message of 32 bytes goes in one piece on a local socket; anything less is a broken one.
    match unsafe { libc::sendmsg(socket.as_raw_fd(), &msg, 0) } {
        n if n == bytes.len() as isize => Ok(()),
        n if n < 0 => Err(io::Error::last_os_error()),
        _ => Err(io::ErrorKind::WriteZero.into()),
    }
}

/// One message, and the descriptor that came with it. None at the end of the socket.
fn receive(socket: &UnixStream) -> io::Result<Option<([u64; WORDS], Option<OwnedFd>)>> {
    let mut bytes = [0u8; WORDS * 8];
    let mut control = [0u32; 16]; // aligned as a cmsghdr is
    let mut iov = libc::iovec { iov_base: bytes.as_mut_ptr().cast(), iov_len: bytes.len() };
    let mut msg: libc::msghdr = unsafe { std::mem::zeroed() };
    msg.msg_iov = &mut iov;
    msg.msg_iovlen = 1;
    msg.msg_control = control.as_mut_ptr().cast();
    msg.msg_controllen = std::mem::size_of_val(&control) as _;
    let n = loop {
        match unsafe { libc::recvmsg(socket.as_raw_fd(), &mut msg, libc::MSG_WAITALL) } {
            n if n < 0 && io::Error::last_os_error().kind() == io::ErrorKind::Interrupted => continue,
            n if n < 0 => return Err(io::Error::last_os_error()),
            n => break n as usize,
        }
    };
    let mut passed = None;
    unsafe {
        let mut header = libc::CMSG_FIRSTHDR(&msg);
        while !header.is_null() {
            if (*header).cmsg_level == libc::SOL_SOCKET && (*header).cmsg_type == libc::SCM_RIGHTS {
                passed = Some(OwnedFd::from_raw_fd(std::ptr::read_unaligned(libc::CMSG_DATA(header).cast::<RawFd>())));
            }
            header = libc::CMSG_NXTHDR(&msg, header);
        }
    }
    if n == 0 {
        return Ok(None);
    }
    // Interrupted part way: the rest has no descriptor with it.
    if n < bytes.len() {
        let mut rest: &UnixStream = socket;
        rest.read_exact(&mut bytes[n..])?;
    }
    let mut words = [0u64; WORDS];
    for (i, w) in words.iter_mut().enumerate() {
        *w = u64::from_le_bytes(bytes[i * 8..i * 8 + 8].try_into().unwrap());
    }
    Ok(Some((words, passed)))
}

/// A writer to a closed socket gets an error, not SIGPIPE.
fn no_sigpipe(socket: &UnixStream) {
    let on: libc::c_int = 1;
    unsafe {
        libc::setsockopt(socket.as_raw_fd(), libc::SOL_SOCKET, libc::SO_NOSIGPIPE, (&on as *const libc::c_int).cast(), 4);
    }
}

// ---- The helper ----

/// The helper's work, until the app closes the socket: a shell for each request.
pub fn serve(socket: UnixStream) {
    no_sigpipe(&socket);
    let Ok(out) = socket.try_clone() else { return };
    let out = Arc::new(Mutex::new(out));
    let mut input = socket;
    loop {
        let mut length = [0u8; 4];
        if input.read_exact(&mut length).is_err() {
            return;
        }
        let length = u32::from_le_bytes(length) as usize;
        if length > LARGEST_REQUEST {
            return;
        }
        let mut body = vec![0u8; length];
        if input.read_exact(&mut body).is_err() {
            return;
        }
        let Ok(request) = serde_json::from_slice::<Request>(&body) else { return };
        start(request, &out);
    }
}

fn start(request: Request, out: &Arc<Mutex<UnixStream>>) {
    let started = (|| {
        let pair = native_pty_system()
            .openpty(PtySize { rows: request.rows, cols: request.cols, pixel_width: 0, pixel_height: 0 })
            .ok()?;
        let mut command = CommandBuilder::new(&request.program);
        command.args(&request.args);
        command.env_clear();
        for (key, value) in &request.env {
            command.env(key, value);
        }
        if let Some(dir) = &request.cwd {
            command.cwd(dir);
        }
        let child = pair.slave.spawn_command(command).ok()?;
        Some((pair.master, child)) // the slave is closed here, so the master sees the end when the shell goes
    })();
    let Some((master, mut child)) = started else {
        let _ = send(&out.lock().unwrap(), [FAILED, request.id, 0, 0], None);
        return;
    };
    let pid = u64::from(child.process_id().unwrap_or(0));
    let _ = send(&out.lock().unwrap(), [SPAWNED, request.id, pid, 0], master.as_raw_fd());
    drop(master); // the app's copy is the only one left
    let out = Arc::clone(out);
    std::thread::spawn(move || {
        let (code, clean) = match child.wait() {
            Ok(status) => (u64::from(status.exit_code()), u64::from(status.success())),
            Err(_) => (1, 0),
        };
        let _ = send(&out.lock().unwrap(), [EXITED, request.id, code, clean], None);
    });
}

// ---- The app's side ----

#[derive(Debug, Default)]
struct Exit {
    status: Mutex<Option<ExitStatus>>,
    known: Condvar,
}

impl Exit {
    fn set(&self, status: ExitStatus) {
        *self.status.lock().unwrap() = Some(status);
        self.known.notify_all();
    }
}

type Reply = (u32, OwnedFd, Arc<Exit>);

#[derive(Default)]
struct Waiting {
    replies: HashMap<u64, mpsc::Sender<Option<Reply>>>,
    exits: HashMap<u64, Arc<Exit>>,
    gone: bool,
}

/// The app's end of the helper.
pub struct Shells {
    requests: Mutex<UnixStream>,
    waiting: Arc<Mutex<Waiting>>,
    next: AtomicU64,
}

impl Shells {
    /// Over a socket whose other end is `serve`.
    pub fn over(socket: UnixStream) -> io::Result<Arc<Self>> {
        no_sigpipe(&socket);
        let replies = socket.try_clone()?;
        let waiting = Arc::new(Mutex::new(Waiting::default()));
        let shared = Arc::clone(&waiting);
        std::thread::Builder::new().name("soltz-shells".into()).spawn(move || {
            while let Ok(Some((words, passed))) = receive(&replies) {
                let [what, id, a, b] = words;
                let mut waiting = shared.lock().unwrap();
                match (what, passed) {
                    (SPAWNED, Some(fd)) => {
                        let exit = Arc::new(Exit::default());
                        waiting.exits.insert(id, Arc::clone(&exit));
                        if let Some(reply) = waiting.replies.remove(&id) {
                            let _ = reply.send(Some((a as u32, fd, exit)));
                        }
                    }
                    (EXITED, _) => {
                        if let Some(exit) = waiting.exits.remove(&id) {
                            exit.set(if b == 1 { ExitStatus::with_exit_code(0) } else if a == 0 {
                                ExitStatus::with_signal("signal")
                            } else {
                                ExitStatus::with_exit_code(a as u32)
                            });
                        }
                    }
                    _ => {
                        if let Some(reply) = waiting.replies.remove(&id) {
                            let _ = reply.send(None);
                        }
                    }
                }
            }
            // The helper is gone: nothing more is known of its shells, and none is started by it again.
            let mut waiting = shared.lock().unwrap();
            waiting.gone = true;
            waiting.replies.clear();
            for (_, exit) in waiting.exits.drain() {
                exit.set(ExitStatus::with_signal("unknown"));
            }
        })?;
        Ok(Arc::new(Self { requests: Mutex::new(socket), waiting, next: AtomicU64::new(1) }))
    }

    fn gone(&self) -> bool {
        self.waiting.lock().unwrap().gone
    }

    /// A shell on a new pty, started by the helper.
    pub fn spawn(
        &self,
        program: &str,
        args: &[String],
        env: Vec<(String, String)>,
        cwd: Option<String>,
        size: PtySize,
    ) -> Result<(Box<dyn MasterPty + Send>, Box<dyn Child + Send + Sync>), String> {
        let id = self.next.fetch_add(1, Ordering::Relaxed);
        let request = Request { id, program: program.into(), args: args.to_vec(), env, cwd, rows: size.rows, cols: size.cols };
        let body = serde_json::to_vec(&request).map_err(|e| e.to_string())?;
        let (tx, rx) = mpsc::channel();
        {
            let mut waiting = self.waiting.lock().unwrap();
            if waiting.gone {
                return Err("Soltz Shells has quit".into());
            }
            waiting.replies.insert(id, tx);
        }
        {
            let mut socket = self.requests.lock().unwrap();
            let sent = socket.write_all(&(body.len() as u32).to_le_bytes()).and_then(|()| socket.write_all(&body));
            if let Err(e) = sent {
                self.waiting.lock().unwrap().replies.remove(&id);
                return Err(format!("Failed to ask Soltz Shells: {e}"));
            }
        }
        match rx.recv_timeout(Duration::from_secs(10)) {
            Ok(Some((pid, fd, exit))) => Ok((Box::new(Master(fd)), Box::new(Remote { pid, exit }))),
            _ => {
                self.waiting.lock().unwrap().replies.remove(&id);
                Err("Failed to spawn shell".into())
            }
        }
    }
}

/// A pty's master the helper passed over.
struct Master(OwnedFd);

impl Master {
    fn copy(&self) -> Result<std::fs::File, anyhow::Error> {
        Ok(std::fs::File::from(self.0.try_clone()?))
    }
}

impl MasterPty for Master {
    fn resize(&self, size: PtySize) -> Result<(), anyhow::Error> {
        let size = libc::winsize { ws_row: size.rows, ws_col: size.cols, ws_xpixel: size.pixel_width, ws_ypixel: size.pixel_height };
        if unsafe { libc::ioctl(self.0.as_raw_fd(), libc::TIOCSWINSZ, &size) } != 0 {
            return Err(io::Error::last_os_error().into());
        }
        Ok(())
    }

    fn get_size(&self) -> Result<PtySize, anyhow::Error> {
        let mut size: libc::winsize = unsafe { std::mem::zeroed() };
        if unsafe { libc::ioctl(self.0.as_raw_fd(), libc::TIOCGWINSZ, &mut size) } != 0 {
            return Err(io::Error::last_os_error().into());
        }
        Ok(PtySize { rows: size.ws_row, cols: size.ws_col, pixel_width: size.ws_xpixel, pixel_height: size.ws_ypixel })
    }

    fn try_clone_reader(&self) -> Result<Box<dyn Read + Send>, anyhow::Error> {
        Ok(Box::new(self.copy()?))
    }

    fn take_writer(&self) -> Result<Box<dyn Write + Send>, anyhow::Error> {
        Ok(Box::new(self.copy()?))
    }

    fn process_group_leader(&self) -> Option<libc::pid_t> {
        match unsafe { libc::tcgetpgrp(self.0.as_raw_fd()) } {
            pid if pid > 0 => Some(pid),
            _ => None,
        }
    }

    fn as_raw_fd(&self) -> Option<RawFd> {
        Some(self.0.as_raw_fd())
    }

    fn tty_name(&self) -> Option<PathBuf> {
        None
    }
}

/// A shell the helper started: its exit is what the helper says of it.
#[derive(Debug)]
struct Remote {
    pid: u32,
    exit: Arc<Exit>,
}

impl ChildKiller for Remote {
    /// As portable-pty kills its own: a hang-up, a moment to go, then for certain.
    fn kill(&mut self) -> io::Result<()> {
        if self.exit.status.lock().unwrap().is_some() {
            return Ok(());
        }
        if unsafe { libc::kill(self.pid as libc::pid_t, libc::SIGHUP) } != 0 {
            return Err(io::Error::last_os_error());
        }
        let deadline = Instant::now() + Duration::from_millis(250);
        let mut status = self.exit.status.lock().unwrap();
        while status.is_none() {
            let now = Instant::now();
            if now >= deadline {
                unsafe { libc::kill(self.pid as libc::pid_t, libc::SIGKILL) };
                break;
            }
            status = self.exit.known.wait_timeout(status, deadline - now).unwrap().0;
        }
        Ok(())
    }

    fn clone_killer(&self) -> Box<dyn ChildKiller + Send + Sync> {
        Box::new(Remote { pid: self.pid, exit: Arc::clone(&self.exit) })
    }
}

impl Child for Remote {
    fn try_wait(&mut self) -> io::Result<Option<ExitStatus>> {
        Ok(self.exit.status.lock().unwrap().clone())
    }

    fn wait(&mut self) -> io::Result<ExitStatus> {
        let mut status = self.exit.status.lock().unwrap();
        loop {
            if let Some(status) = status.clone() {
                return Ok(status);
            }
            status = self.exit.known.wait(status).unwrap();
        }
    }

    fn process_id(&self) -> Option<u32> {
        Some(self.pid)
    }
}

// ---- Starting the helper ----

static RUNNING: Mutex<(Option<Arc<Shells>>, Option<Instant>)> = Mutex::new((None, None));

/// The helper, started the first time a shell is asked for, and again after it quit; None where there is no
/// helper beside the app (a test binary, the demo) or it cannot be started, and then not tried again for a while.
pub fn running() -> Option<Arc<Shells>> {
    let mut running = RUNNING.lock().unwrap();
    if let Some(shells) = &running.0 {
        if !shells.gone() {
            return Some(Arc::clone(shells));
        }
    }
    if running.1.is_some_and(|tried| tried.elapsed() < Duration::from_secs(30)) {
        return None;
    }
    running.1 = Some(Instant::now());
    running.0 = helper().and_then(|path| launch(&path).ok());
    running.0.clone()
}

/// `Contents/Helpers/Soltz Shells.app` beside the app's executable.
fn helper() -> Option<PathBuf> {
    let exe = std::env::current_exe().ok()?;
    let contents = exe.parent()?.parent()?;
    let path = contents.join("Helpers/Soltz Shells.app/Contents/MacOS/Soltz Shells");
    path.is_file().then_some(path)
}

fn xml(text: &str) -> String {
    text.replace('&', "&amp;").replace('<', "&lt;").replace('>', "&gt;")
}

fn launch(helper: &Path) -> io::Result<Arc<Shells>> {
    let uid = unsafe { libc::getuid() };
    // A folder only this user can open (mkdtemp makes it 700), under the user's own temporary folder.
    let base = std::env::temp_dir().join("soltz-shells.XXXXXX");
    let mut template = std::ffi::CString::new(base.as_os_str().as_encoded_bytes()).map_err(io::Error::other)?.into_bytes_with_nul();
    if unsafe { libc::mkdtemp(template.as_mut_ptr().cast()) }.is_null() {
        return Err(io::Error::last_os_error());
    }
    template.pop();
    let dir = PathBuf::from(String::from_utf8(template).map_err(io::Error::other)?);
    let result = (|| {
        let socket = dir.join("s");
        let listener = UnixListener::bind(&socket)?;
        let label = format!("app.soltz.shells.{}", std::process::id());
        let plist = dir.join("job.plist");
        std::fs::write(
            &plist,
            format!(
                r#"<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>Label</key><string>{label}</string>
<key>ProgramArguments</key><array><string>{helper}</string><string>{socket}</string><string>{label}</string></array>
<key>RunAtLoad</key><true/>
<key>AbandonProcessGroup</key><true/>
<key>ProcessType</key><string>Interactive</string>
</dict></plist>
"#,
                label = label,
                helper = xml(&helper.to_string_lossy()),
                socket = xml(&socket.to_string_lossy()),
            ),
        )?;
        let booted = std::process::Command::new("/bin/launchctl")
            .args(["bootstrap", &format!("gui/{uid}")])
            .arg(&plist)
            .stdout(std::process::Stdio::null())
            .stderr(std::process::Stdio::null())
            .status()?;
        if !booted.success() {
            return Err(io::Error::other("launchctl bootstrap failed"));
        }
        listener.set_nonblocking(true)?;
        let deadline = Instant::now() + Duration::from_secs(5);
        let stream = loop {
            match listener.accept() {
                Ok((stream, _)) => break stream,
                Err(e) if e.kind() == io::ErrorKind::WouldBlock && Instant::now() < deadline => {
                    std::thread::sleep(Duration::from_millis(5));
                }
                Err(e) => {
                    let _ = std::process::Command::new("/bin/launchctl").args(["bootout", &format!("gui/{uid}/{label}")]).status();
                    return Err(e);
                }
            }
        };
        stream.set_nonblocking(false)?;
        let (mut peer, mut group) = (0, 0);
        if unsafe { libc::getpeereid(stream.as_raw_fd(), &mut peer, &mut group) } != 0 || peer != uid {
            return Err(io::Error::other("not this user's helper"));
        }
        Shells::over(stream)
    })();
    let _ = std::fs::remove_dir_all(&dir); // launchd has read the job, the helper is connected or never will be
    result
}
