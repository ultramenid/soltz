// SPDX-License-Identifier: AGPL-3.0-only
//! Soltz Shells: started by launchd for the app, with the app's socket and the job's label (`shells::launch`).
//! It starts the app's local shells until the app closes the socket, then takes its job out of launchd.

#[cfg(target_os = "macos")]
fn main() {
    // A program started from a shell gets SIGPIPE back, as from any terminal: Rust ignores it, and an ignored
    // signal is inherited.
    unsafe { libc::signal(libc::SIGPIPE, libc::SIG_DFL) };
    let mut args = std::env::args().skip(1);
    let (Some(socket), Some(label)) = (args.next(), args.next()) else { std::process::exit(2) };
    if let Ok(stream) = std::os::unix::net::UnixStream::connect(&socket) {
        soltz_core::shells::serve(stream);
    }
    // Not to be started again: the job was the app's, and the app is gone.
    let _ = std::process::Command::new("/bin/launchctl").args(["remove", &label]).status();
}

#[cfg(not(target_os = "macos"))]
fn main() {}
