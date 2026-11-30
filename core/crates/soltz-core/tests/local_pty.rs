// SPDX-License-Identifier: AGPL-3.0-only
mod common;

use common::{wait_for, Recorder};
use soltz_core::api::Core;
use std::sync::Arc;

/// Whether a row of the rendered terminal reads `line`: the command's output, not
/// the typed command (the user's own shell and prompt draw around both).
fn on_screen(sink: &Recorder, line: &str) -> bool {
    let mut terminal = vt100::Parser::new(24, 80, 0);
    terminal.process(&sink.bytes());
    terminal
        .screen()
        .contents()
        .lines()
        .any(|row| row.trim_end() == line)
}

#[tokio::test]
async fn a_local_shell_runs_what_is_written_and_reports_its_exit() {
    let sink = Arc::new(Recorder::default());
    let shell = Core::new()
        .open_local_shell(sink.clone(), 80, 24, None)
        .await
        .unwrap();

    shell
        .clone()
        .write(b"echo soltz-ok\n".to_vec())
        .await
        .unwrap();
    wait_for("soltz-ok", || on_screen(&sink, "soltz-ok")).await;

    shell.clone().resize(100, 30).await.unwrap();
    shell.clone().write(b"exit\n".to_vec()).await.unwrap();
    wait_for("the close", || sink.closed().is_some()).await;
    assert_eq!(sink.closed(), Some(true), "`exit` is a clean exit");
    shell.close().await.unwrap();
}

#[tokio::test]
async fn a_local_shell_starts_in_the_directory_it_is_given() {
    let dir = std::env::temp_dir().canonicalize().unwrap();
    let dir = dir.to_str().unwrap();
    let sink = Arc::new(Recorder::default());
    let shell = Core::new()
        .open_local_shell(sink.clone(), 80, 24, Some(dir.into()))
        .await
        .unwrap();

    shell.clone().write(b"pwd -P\n".to_vec()).await.unwrap();
    wait_for("its directory", || on_screen(&sink, dir)).await;
    shell.close().await.unwrap();
}

#[tokio::test]
async fn a_local_shell_names_the_process_in_front_in_its_terminal() {
    let sink = Arc::new(Recorder::default());
    let shell = Core::new()
        .open_local_shell(sink.clone(), 80, 24, None)
        .await
        .unwrap();
    // Asked off the runtime, as the app asks it.
    let front = || {
        let shell = shell.clone();
        tokio::task::spawn_blocking(move || shell.foreground())
    };
    let idle = front().await.unwrap().expect("the shell itself");

    shell.clone().write(b"sleep 30\n".to_vec()).await.unwrap();
    let mut busy = idle;
    for _ in 0..100 {
        busy = front().await.unwrap().unwrap();
        if busy != idle {
            break;
        }
        tokio::time::sleep(std::time::Duration::from_millis(50)).await;
    }
    assert_ne!(busy, idle, "`sleep` is in front while it runs");
    shell.close().await.unwrap();
}

/// The pty holds about a kilobyte, and does not block: what does not fit at once is waited for, not dropped.
#[tokio::test]
async fn a_paste_larger_than_the_pty_holds_reaches_the_shell_whole() {
    let sink = Arc::new(Recorder::default());
    let shell = Core::new()
        .open_local_shell(sink.clone(), 80, 24, None)
        .await
        .unwrap();

    // Raw, so no line is too long for the terminal's line editing; the count is on a row of its own.
    shell
        .clone()
        .write(b"stty raw -echo; head -c 300000 | wc -c | tr -d ' ' | sed 's/^/pasted=/'; stty sane; echo\n".to_vec())
        .await
        .unwrap();
    tokio::time::sleep(std::time::Duration::from_millis(500)).await;
    shell.clone().write(vec![b'x'; 300_000]).await.unwrap();
    wait_for("the count", || on_screen(&sink, "pasted=300000")).await;

    shell.clone().write(b"exit\n".to_vec()).await.unwrap();
    wait_for("the close", || sink.closed().is_some()).await;
    shell.close().await.unwrap();
}
