// SPDX-License-Identifier: AGPL-3.0-only
//! The helper that starts local shells (`soltz_core::shells`), both ends over a socket pair: no launchd.
#![cfg(target_os = "macos")]

use portable_pty::PtySize;
use soltz_core::shells::{serve, Shells};
use std::io::Read;
use std::os::unix::net::UnixStream;
use std::time::{Duration, Instant};

fn pair() -> std::sync::Arc<Shells> {
    let (app, helper) = UnixStream::pair().unwrap();
    std::thread::spawn(move || serve(helper));
    Shells::over(app).unwrap()
}

fn size() -> PtySize {
    PtySize { rows: 24, cols: 80, pixel_width: 0, pixel_height: 0 }
}

fn env() -> Vec<(String, String)> {
    vec![("PATH".into(), "/usr/bin:/bin".into()), ("SOLTZ_PROBE".into(), "here".into())]
}

/// Everything the pty says until the shell has gone.
fn output(mut reader: Box<dyn Read + Send>) -> String {
    let mut all = Vec::new();
    let mut buf = [0u8; 4096];
    while let Ok(n) = reader.read(&mut buf) {
        if n == 0 {
            break;
        }
        all.extend_from_slice(&buf[..n]);
    }
    String::from_utf8_lossy(&all).into_owned()
}

#[test]
fn a_shell_the_helper_starts_runs_on_its_pty_in_its_folder_and_reports_its_exit() {
    let shells = pair();
    let dir = std::env::temp_dir().canonicalize().unwrap();
    let script = "echo \"$SOLTZ_PROBE $(pwd) $(stty size)\"; exit 3".to_string();
    let (master, mut child) = shells
        .spawn("/bin/sh", &["-c".into(), script], env(), Some(dir.to_string_lossy().into()), size())
        .unwrap();
    let text = output(master.try_clone_reader().unwrap());
    assert!(text.contains(&format!("here {} 24 80", dir.display())), "{text:?}");
    let status = child.wait().unwrap();
    assert!(!status.success());
    assert_eq!(status.exit_code(), 3);
}

#[test]
fn a_clean_exit_is_clean_and_a_killed_shell_ends() {
    let shells = pair();
    let (_master, mut child) = shells.spawn("/bin/sh", &["-c".into(), "exit 0".into()], env(), None, size()).unwrap();
    assert!(child.wait().unwrap().success());

    let (master, mut child) = shells.spawn("/bin/sh", &["-c".into(), "sleep 30".into()], env(), None, size()).unwrap();
    assert!(master.process_group_leader().is_some(), "the shell leads the pty's job");
    let started = Instant::now();
    child.kill().unwrap();
    assert!(!child.wait().unwrap().success());
    assert!(started.elapsed() < Duration::from_secs(5));
}

#[test]
fn a_program_that_cannot_start_is_an_error_and_the_helper_carries_on() {
    let shells = pair();
    assert!(shells.spawn("/nonexistent/shell", &[], env(), None, size()).is_err());
    let (_master, mut child) = shells.spawn("/bin/sh", &["-c".into(), "exit 0".into()], env(), None, size()).unwrap();
    assert!(child.wait().unwrap().success());
}
