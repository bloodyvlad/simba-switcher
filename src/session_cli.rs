use otc_switcher::{detector::Detector, layout::Layout, replay::ReplaySession};
use std::io::BufRead;

pub fn run(detector: &Detector, source: Layout, input: impl BufRead) -> Result<(), String> {
    let mut session = ReplaySession::new(detector, source)?;
    let mut displayed = false;
    for (i, line) in input.lines().enumerate() {
        let line = line.map_err(|e| format!("stdin: {e}"))?;
        if line.is_empty() || line.starts_with('#') {
            continue;
        }
        if line == "show" {
            show(&session);
            displayed = true;
            continue;
        }
        apply_command(&mut session, &line).map_err(|e| format!("stdin:{}: {e}", i + 1))?;
        displayed = false;
    }
    if !displayed {
        show(&session);
    }
    Ok(())
}

fn apply_command(session: &mut ReplaySession<'_>, line: &str) -> Result<(), String> {
    let (action, arg) = line.split_once(' ').unwrap_or((line, ""));
    match (action, arg) {
        ("keys", text) => session.keys(text)?,
        ("space", "") => session.keys(" ")?,
        ("left", "") => session.left(),
        ("right", "") => session.right(),
        ("pause", "") => session.pause(true),
        ("resume", "") => session.pause(false),
        ("toggle", "") => session.pause(!session.paused()),
        ("focus", app) if !app.trim().is_empty() => session.focus(app.trim()),
        ("exclude", "") => {
            let app = session.app().to_owned();
            session.exclude(&app);
        }
        ("bind", code) => {
            let layout = code.parse().map_err(|e| format!("{code}: {e}"))?;
            let app = session.app().to_owned();
            session.bind(&app, layout)?;
        }
        ("clear", "") => {
            let app = session.app().to_owned();
            session.clear_rule(&app);
        }
        _ => return Err(format!("unknown command or unexpected argument: {line:?}")),
    }
    Ok(())
}

fn show(session: &ReplaySession<'_>) {
    println!("app: {}", session.app());
    println!("paused: {}", session.paused());
    println!("text: {:?}", session.editor().text());
    println!("layout: {}", session.editor().layout());
}
