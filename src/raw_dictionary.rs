//! Downloaded word lists are imported off the typing path. Each open index
//! owns its small, immutable FST, independent of later file replacements.
use bzip2::read::MultiBzDecoder;
use flate2::read::MultiGzDecoder;
use fst::{set::OpBuilder, Set, SetBuilder, Streamer};
use std::{
    ffi::{c_char, c_void, CStr},
    fs::{self, File},
    io::{BufRead, BufReader, BufWriter, Read},
    path::Path,
    ptr,
};
use unicode_normalization::{char::is_combining_mark, UnicodeNormalization};

type Dictionary = Set<Vec<u8>>;
type Result<T> = std::result::Result<T, Box<dyn std::error::Error>>;

const MAX_DOWNLOAD: u64 = 128 * 1024 * 1024;
const MAX_EXPANDED: u64 = 512 * 1024 * 1024;
const MAX_INDEX: u64 = 64 * 1024 * 1024;
const MAX_LINE: u64 = 64 * 1024;
const CHUNK_SIZE: usize = 131_072;

#[derive(Clone, Copy)]
enum Format {
    Vesum,
    Hunspell,
    Words,
    Frequency,
    GzipFrequency,
    Lexc,
}

impl Format {
    fn parse(name: &str) -> Option<Self> {
        match name {
            "vesum" => Some(Self::Vesum),
            "hunspell" => Some(Self::Hunspell),
            "words" => Some(Self::Words),
            "frequency" => Some(Self::Frequency),
            "frequency_gzip" => Some(Self::GzipFrequency),
            "lexc" => Some(Self::Lexc),
            _ => None,
        }
    }

    fn word(self, line: &str) -> Option<&str> {
        let line = line.trim_start_matches('\u{feff}');
        // Some Hunspell files indent a preface or copyright notice.
        if matches!(self, Self::Hunspell) && line.starts_with(char::is_whitespace) {
            return None;
        }
        let line = line.trim();
        if line.starts_with('#') {
            return None;
        }
        let mut fields = line.split_whitespace();
        let token = fields.next()?;
        match self {
            Self::Vesum => {
                let tag = fields.next()?;
                if tag.split(':').any(|s| matches!(s, "bad" | "abbr")) {
                    return None;
                }
                Some(token)
            }
            // A .dic contains stems and explicit forms. Flags and morphology
            // describe the entry, never characters belonging to its spelling.
            Self::Hunspell => token.split('/').next(),
            Self::Words => Some(line),
            Self::Frequency | Self::GzipFrequency => {
                fields.next()?.parse::<f64>().ok()?;
                Some(token)
            }
            Self::Lexc => {
                // GiellaLT records use "headword+tags:stem continuation ;".
                // A missing stem means the spelling is also the stem.
                if token == "LEXICON" || token.starts_with('!') || !line.contains(';') {
                    return None;
                }
                if fields.next()?.starts_with([';', '!']) {
                    return None;
                }
                token.split(['+', ':']).next()
            }
        }
    }
}

fn normalized(word: &str) -> String {
    word.chars()
        .map(|c| match c {
            '’' | 'ʼ' | '‘' => '\'',
            _ => c,
        })
        .flat_map(char::to_lowercase)
        .nfc()
        .collect()
}

fn usable(word: &str) -> bool {
    let mut letters = 0;
    let mut capitals = 0;
    if word.len() > 4 * 96 {
        return false;
    }
    for c in word.chars() {
        if c.is_alphabetic() {
            letters += 1;
            // Unilex uses uppercase for ordinary Cherokee and Osage spellings.
            let uppercase_script = matches!(c, '\u{13a0}'..='\u{13f5}' | '\u{104b0}'..='\u{104d3}');
            capitals += usize::from(c.is_uppercase() && !uppercase_script);
        } else if !is_combining_mark(c)
            && !matches!(c, '\'' | '’' | 'ʼ' | '‘' | '-' | '\u{200c}' | '\u{200d}')
        {
            return false;
        }
    }
    // Avoid treating acronyms and initials as evidence for lowercase shortcuts.
    (1..=96).contains(&letters) && capitals < letters && (letters > 2 || capitals == 0)
}

// VESUM contains millions of unsorted inflections. Compress each sorted run
// first, then merge the runs so the full uncompressed corpus never lives in RAM.
fn sorted_run(keys: &mut Vec<String>) -> Result<Dictionary> {
    keys.sort_unstable();
    keys.dedup();
    Ok(Set::from_iter(keys.drain(..))?)
}

fn compile(reader: impl Read, format: Format, out: &File) -> Result<u64> {
    let mut reader = BufReader::new(reader);
    let mut runs = Vec::new();
    let mut keys = Vec::with_capacity(CHUNK_SIZE);
    let mut line = String::new();
    let mut bytes = 0;
    loop {
        line.clear();
        let n = reader.by_ref().take(MAX_LINE + 1).read_line(&mut line)? as u64;
        if n == 0 {
            break;
        }
        bytes += n;
        if n > MAX_LINE || bytes > MAX_EXPANDED {
            return Err("dictionary size limit exceeded".into());
        }
        if let Some(word) = format.word(&line).filter(|word| usable(word)) {
            keys.push(normalized(word));
            if keys.len() == CHUNK_SIZE {
                runs.push(sorted_run(&mut keys)?);
            }
        }
    }
    if !keys.is_empty() {
        runs.push(sorted_run(&mut keys)?);
    }
    if runs.is_empty() {
        return Err("no usable words".into());
    }
    let mut streams = OpBuilder::new();
    for run in &runs {
        streams.push(run);
    }
    let mut union = streams.union();
    let mut builder = SetBuilder::new(BufWriter::new(out))?;
    let mut count = 0;
    while let Some(key) = union.next() {
        builder.insert(key)?;
        count += 1;
    }
    builder.finish()?;
    if out.metadata()?.len() > MAX_INDEX {
        return Err("dictionary index too large".into());
    }
    Ok(count)
}

fn build(format: Format, input: &Path, output: &Path) -> Result<u64> {
    let source = File::open(input)?;
    let metadata = source.metadata()?;
    if !metadata.is_file() || metadata.len() > MAX_DOWNLOAD {
        return Err("invalid dictionary input".into());
    }
    let out = File::create_new(output)?;
    let result = match format {
        Format::Vesum => compile(MultiBzDecoder::new(source), format, &out),
        Format::GzipFrequency => compile(MultiGzDecoder::new(source), format, &out),
        _ => compile(source, format, &out),
    };
    if result.is_err() {
        let _ = fs::remove_file(output);
    }
    result
}

fn open(path: &Path) -> Result<Dictionary> {
    let file = File::open(path)?;
    let metadata = file.metadata()?;
    if !metadata.is_file() || !(36..=MAX_INDEX).contains(&metadata.len()) {
        return Err("invalid index size".into());
    }
    let mut bytes = Vec::with_capacity(metadata.len() as usize);
    file.take(MAX_INDEX + 1).read_to_end(&mut bytes)?;
    if bytes.len() as u64 != metadata.len() {
        return Err("index changed while loading".into());
    }
    let set = Set::new(bytes)?;
    set.as_fst().verify()?;
    if set.is_empty() {
        return Err("empty dictionary index".into());
    }
    Ok(set)
}

// All pointers from the macOS adapter remain valid for the duration of a
// call. Handles are only closed once all their readers have finished.
unsafe fn string<'a>(value: *const c_char) -> Option<&'a str> {
    if value.is_null() {
        return None;
    }
    CStr::from_ptr(value).to_str().ok()
}

#[no_mangle]
pub unsafe extern "C" fn simba_build_dictionary(
    format: *const c_char,
    input: *const c_char,
    output: *const c_char,
) -> u64 {
    let (Some(format), Some(input), Some(output)) = (
        string(format).and_then(Format::parse),
        string(input),
        string(output),
    ) else {
        return 0;
    };
    build(format, Path::new(input), Path::new(output)).unwrap_or(0)
}

#[no_mangle]
pub unsafe extern "C" fn simba_open_dictionary(path: *const c_char) -> *mut c_void {
    match string(path).and_then(|s| open(Path::new(s)).ok()) {
        Some(index) => Box::into_raw(Box::new(index)).cast(),
        None => ptr::null_mut(),
    }
}

#[no_mangle]
pub unsafe extern "C" fn simba_dictionary_count(handle: *const c_void) -> u64 {
    handle
        .cast::<Dictionary>()
        .as_ref()
        .map_or(0, |set| set.len() as u64)
}

#[no_mangle]
pub unsafe extern "C" fn simba_dictionary_contains(
    handle: *const c_void,
    word: *const c_char,
) -> bool {
    let (Some(index), Some(word)) = (handle.cast::<Dictionary>().as_ref(), string(word)) else {
        return false;
    };
    word.len() <= 4 * 96 && index.contains(normalized(word))
}

#[no_mangle]
pub unsafe extern "C" fn simba_close_dictionary(handle: *mut c_void) {
    if !handle.is_null() {
        drop(Box::from_raw(handle.cast::<Dictionary>()));
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use bzip2::write::BzEncoder;
    use flate2::write::GzEncoder;
    use std::{env, ffi::CString, io::Write};

    #[test]
    fn imports_spellings_and_validates_the_index() {
        let folder = env::temp_dir().join(format!("simba-dictionaries-{}", std::process::id()));
        fs::create_dir(&folder).unwrap();
        let input = folder.join("input");
        let output = folder.join("output");
        let raw_input = CString::new(input.to_str().unwrap()).unwrap();
        let raw_output = CString::new(output.to_str().unwrap()).unwrap();
        // The published archive splits UTF-8 characters between bzip2 members.
        let forms =
            "локація noun:f:v_naz\n  локаціях noun:p:v_mis\n  прівет noun:bad\n  аб noun:abbr\n";
        let mut vesum = Vec::new();
        for part in [&forms.as_bytes()[..1], &forms.as_bytes()[1..]] {
            let mut encoder = BzEncoder::new(&mut vesum, bzip2::Compression::fast());
            encoder.write_all(part).unwrap();
            encoder.finish().unwrap();
        }
        let mut gzip = GzEncoder::new(Vec::new(), flate2::Compression::fast());
        gzip.write_all("ᎠᎢᏎᎢ 19695\n".as_bytes()).unwrap();
        let fixtures = [
            ("vesum", vesum, vec!["Локація", "локаціях"]),
            (
                "lexc",
                "LEXICON nouns\n! note ;\nFirstComponent ;\nmoonjiš+N+Sem/Time:moonjiš Rnoun ;\nпе̄ййв 1DA ;\n"
                    .as_bytes()
                    .to_vec(),
                vec!["moonjiš", "пе̄ййв"],
            ),
            ("frequency_gzip", gzip.finish().unwrap(), vec!["ᎠᎢᏎᎢ"]),
            (
                "words",
                "п'ять\nп’ять\nUSB\n".as_bytes().to_vec(),
                vec!["Пʼять"],
            ),
            (
                "frequency",
                "Form\tFrequency\n# header\nकृपया\t309\n".as_bytes().to_vec(),
                vec!["कृपया"],
            ),
            (
                "hunspell",
                "\u{feff}4 # count\ncafé/SS\tst:café\nBa/B\nhelp/M\nUSA\n"
                    .as_bytes()
                    .to_vec(),
                vec!["CAFE\u{301}", "help"],
            ),
        ];
        for (format, data, words) in fixtures {
            fs::write(&input, data).unwrap();
            let name = CString::new(format).unwrap();
            let build = || unsafe {
                simba_build_dictionary(name.as_ptr(), raw_input.as_ptr(), raw_output.as_ptr())
            };
            assert_eq!(build(), words.len() as u64, "{format}");
            assert_eq!(build(), 0, "must not overwrite a published index");
            let handle = unsafe { simba_open_dictionary(raw_output.as_ptr()) };
            assert!(!handle.is_null());
            assert_eq!(
                unsafe { simba_dictionary_count(handle) },
                words.len() as u64
            );
            let mut corrupt = fs::read(&output).unwrap();
            corrupt[16] ^= 1;
            fs::write(&output, corrupt).unwrap();
            assert!(open(&output).is_err());
            fs::remove_file(&output).unwrap();
            for word in words {
                let query = CString::new(word).unwrap();
                assert!(
                    unsafe { simba_dictionary_contains(handle, query.as_ptr()) },
                    "{word}"
                );
            }
            unsafe { simba_close_dictionary(handle) };
        }
        fs::write(&input, b"broken").unwrap();
        assert!(build(Format::Vesum, &input, &output).is_err());
        assert!(!output.exists());
        assert!(open(&input).is_err());
        fs::remove_dir_all(&folder).unwrap();
    }
}
