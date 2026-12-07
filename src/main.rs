mod session_cli;

use otc_switcher::{detector::Detector, layout::Layout, replay::replay};
use std::{env, fs, hint::black_box, process::ExitCode, time::Instant};
use Layout::*;

const USAGE: &str = "Usage:
  otc-switcher [--words PATH] [--protect PATH] replay LAYOUTS START PHYSICAL_KEYS
  otc-switcher [--words PATH] [--protect PATH] session LAYOUTS START
  otc-switcher [--words PATH] [--protect PATH] bench

LAYOUTS is a comma-separated selection such as en,es,de,uk,ru.
START is one selected layout. PHYSICAL_KEYS uses US keycap labels.
Space, Tab and newline finish a word. Quote spaces.
--words files contain layout<TAB>word lines. --protect files contain
one keep-as-typed term per line. Both options may be repeated.
session reads commands from stdin. Commands include keys TEXT, space, left,
right, pause, resume, toggle, focus APP, exclude, bind LAYOUT, clear and show.";

fn main() -> ExitCode {
    match run(env::args().skip(1).collect()) {
        Ok(()) => ExitCode::SUCCESS,
        Err(message) => {
            eprintln!("{message}");
            ExitCode::FAILURE
        }
    }
}

fn run(args: Vec<String>) -> Result<(), String> {
    let mut command = args.as_slice();
    let mut packs = Vec::new();
    while let [flag, file, rest @ ..] = command {
        let kind = match flag.as_str() {
            "--words" => Pack::Words,
            "--protect" => Pack::Protect,
            _ => break,
        };
        packs.push((kind, file.as_str()));
        command = rest;
    }
    match command {
        [flag] if flag == "--help" || flag == "-h" => println!("{USAGE}"),
        [cmd, layouts, start, keys] if cmd == "replay" => {
            let detector = build_detector(parse_layouts(layouts)?, &packs)?;
            let source = start
                .parse()
                .map_err(|e| format!("invalid starting layout: {e}"))?;
            let editor = replay(&detector, source, keys)?;
            println!("text: {:?}", editor.text());
            println!("layout: {}", editor.layout());
        }
        [cmd, layouts, start] if cmd == "session" => {
            let detector = build_detector(parse_layouts(layouts)?, &packs)?;
            let source = start
                .parse()
                .map_err(|e| format!("invalid starting layout: {e}"))?;
            session_cli::run(&detector, source, std::io::stdin().lock())?;
        }
        [cmd] if cmd == "bench" => {
            let detector = build_detector(vec![En, Es, De, Uk, Ru], &packs)?;
            benchmark(&detector);
        }
        _ => return Err(USAGE.to_owned()),
    }
    Ok(())
}

fn parse_layouts(codes: &str) -> Result<Vec<Layout>, String> {
    codes
        .split(',')
        .map(|code| code.parse().map_err(|e| format!("{code}: {e}")))
        .collect()
}

#[derive(Copy, Clone)]
enum Pack {
    Words,
    Protect,
}

fn build_detector(layouts: Vec<Layout>, packs: &[(Pack, &str)]) -> Result<Detector, String> {
    let mut detector = Detector::new(layouts)?;
    for &(kind, path) in packs {
        let file = fs::read_to_string(path).map_err(|e| format!("{path}: {e}"))?;
        for (i, line) in file.lines().enumerate() {
            if line.is_empty() || line.starts_with('#') {
                continue;
            }
            let outcome = match kind {
                Pack::Protect => detector.protect(line),
                Pack::Words => add_word_line(&mut detector, line),
            };
            outcome.map_err(|message| format!("{path}:{}: {message}", i + 1))?;
        }
    }
    Ok(detector)
}

fn add_word_line(detector: &mut Detector, line: &str) -> Result<(), &'static str> {
    let (code, word) = line.split_once('\t').ok_or("expected layout<TAB>word")?;
    if word.contains('\t') {
        return Err("expected layout<TAB>word");
    }
    detector.add_word(code.parse()?, word)
}

fn benchmark(detector: &Detector) {
    // Physical US-key labels regardless of the starting layout.
    let cases = [
        (En, "ghcr"),
        (En, "ghbdsn"),
        (En, "ghbdtn"),
        (En, "ma;ana"),
        (En, "sch;n"),
        (En, "hotel"),
        (En, "ntcn"),
        (En, "jq"),
        (Uk, "hello"),
        (Ru, "hello"),
        (Es, "sch;n"),
        (De, "ma;ana"),
        (En, "localhost"),
        (En, "kubectl"),
        (En, "nfr"),
        (En, "unknownZZ"),
    ];
    for &(source, keys) in &cases {
        black_box(detector.decide(source, keys));
    }
    let mut times = Vec::with_capacity(1000 * cases.len());
    let mut corrections = 0;
    for round in 0..1000 {
        for offset in 0..cases.len() {
            let (source, keys) = cases[(round + offset) % cases.len()];
            let start = Instant::now();
            let result = black_box(detector.decide(black_box(source), black_box(keys)));
            times.push(start.elapsed().as_nanos());
            corrections += usize::from(result.is_some());
        }
    }
    times.sort_unstable();
    let percentile_us = |p: usize| times[(times.len() * p).div_ceil(100) - 1] as f64 / 1000.0;
    println!(
        "{} warm decisions, {} inputs, {corrections} corrections, 5 layouts",
        times.len(),
        cases.len()
    );
    println!(
        "detector only (µs): p50 {:.2}, p95 {:.2}, p99 {:.2}",
        percentile_us(50),
        percentile_us(95),
        percentile_us(99)
    );
}
