//! Romanized lyrics: Latin letters for songs written in other scripts.
//!
//! Covered without any dictionary: the Indian scripts (Devanagari, Bengali,
//! Gurmukhi, Gujarati, Odia, Tamil, Telugu, Kannada, Malayalam, which share
//! one layout in Unicode), Korean Hangul, Japanese kana, Cyrillic and Greek.
//! Kanji and Chinese characters need a dictionary and stay as they are.
//!
//! The Indian scripts are written the way fans write lyrics ("tere bina",
//! "nuvvu nenu"), not in scholarly transliteration.

/// The line in Latin letters, or None when nothing in it is romanized.
pub fn romanize(text: &str) -> Option<String> {
    if !needs(text) {
        return None;
    }
    let chars: Vec<char> = text.chars().collect();
    let mut out = String::with_capacity(text.len() + 8);
    let mut i = 0;
    while i < chars.len() {
        let c = chars[i];
        if let Some(base) = indic_base(c) {
            i = indic_word(&chars, i, base, &mut out);
        } else if ('\u{AC00}'..='\u{D7A3}').contains(&c) {
            hangul(c, &mut out);
            i += 1;
        } else if is_kana(c) {
            i = kana(&chars, i, &mut out);
        } else if let Some(s) = cyrillic(c).or_else(|| greek(c)) {
            out.push_str(s);
            i += 1;
        } else {
            out.push(c);
            i += 1;
        }
    }
    // Capitalise the line, as lyrics are.
    let mut cs = out.chars();
    let first = cs.next()?;
    Some(first.to_uppercase().chain(cs).collect())
}

/// Whether a line has anything this module romanizes.
pub fn needs(text: &str) -> bool {
    text.chars().any(|c| {
        indic_base(c).is_some()
            || ('\u{AC00}'..='\u{D7A3}').contains(&c)
            || is_kana(c)
            || cyrillic(c).is_some()
            || greek(c).is_some()
    })
}

// ---- Indian scripts -------------------------------------------------------------

/// The start of the Unicode block of an Indian script letter.
fn indic_base(c: char) -> Option<u32> {
    let u = c as u32;
    (0x0900..=0x0D7F).contains(&u).then_some(u & !0x7F)
}

/// Independent vowels, by offset in the block.
fn indic_vowel(o: u32) -> Option<&'static str> {
    Some(match o {
        0x05 => "a",
        0x06 => "aa",
        0x07 => "i",
        0x08 => "ee",
        0x09 => "u",
        0x0A => "oo",
        0x0B => "ri",
        0x0C => "li",
        0x0D..=0x0F => "e",
        0x10 => "ai",
        0x11..=0x13 => "o",
        0x14 => "au",
        0x60 => "ri",
        0x61 => "li",
        _ => return None,
    })
}

/// Consonants, by offset in the block.
fn indic_consonant(o: u32) -> Option<&'static str> {
    Some(match o {
        0x15 => "k",
        0x16 => "kh",
        0x17 => "g",
        0x18 => "gh",
        0x19 => "ng",
        0x1A => "ch",
        0x1B => "chh",
        0x1C => "j",
        0x1D => "jh",
        0x1E => "ny",
        0x1F => "t",
        0x20 => "th",
        0x21 => "d",
        0x22 => "dh",
        0x23 => "n",
        0x24 => "t",
        0x25 => "th",
        0x26 => "d",
        0x27 => "dh",
        0x28 | 0x29 => "n",
        0x2A => "p",
        0x2B => "ph",
        0x2C => "b",
        0x2D => "bh",
        0x2E => "m",
        0x2F => "y",
        0x30 | 0x31 => "r",
        0x32 | 0x33 => "l",
        0x34 => "zh",
        0x35 => "v",
        0x36 | 0x37 => "sh",
        0x38 => "s",
        0x39 => "h",
        _ => return None,
    })
}

/// Vowel signs that follow a consonant.
fn indic_sign(o: u32) -> Option<&'static str> {
    Some(match o {
        0x3E => "aa",
        0x3F => "i",
        0x40 => "ee",
        0x41 => "u",
        0x42 => "oo",
        0x43 | 0x44 => "ri",
        0x45..=0x47 => "e",
        0x48 => "ai",
        0x49..=0x4B => "o",
        0x4C => "au",
        0x62 | 0x63 => "li",
        _ => return None,
    })
}

/// Devanagari letters with a dot (nukta): the Urdu and Persian sounds.
fn nukta(base: &str) -> &'static str {
    match base {
        "k" => "q",
        "kh" => "kh",
        "g" => "gh",
        "j" => "z",
        "d" => "r",
        "dh" => "rh",
        "ph" => "f",
        "y" => "y",
        _ => "",
    }
}

/// One word of an Indian script; returns where it ends.
fn indic_word(chars: &[char], start: usize, base: u32, out: &mut String) -> usize {
    let hindi = base == 0x0900;
    let mut word = String::new();
    // Whether the last letter is a consonant still carrying its "a".
    let mut pending = false;
    let mut syllables = 0;
    let mut i = start;
    while i < chars.len() {
        let c = chars[i];
        if indic_base(c) != Some(base) {
            break;
        }
        let o = c as u32 - base;
        let next = chars.get(i + 1).map(|&n| n as u32).filter(|n| n & !0x7F == base).map(|n| n - base);
        if let Some(mut cons) = indic_consonant(o).map(str::to_string) {
            if pending {
                word.push('a');
            }
            let mut skip = 0;
            if next == Some(0x3C) {
                let n = nukta(&cons);
                if !n.is_empty() {
                    cons = n.to_string();
                }
                skip = 1;
            }
            word.push_str(&cons);
            pending = true;
            syllables += 1;
            i += 1 + skip;
            continue;
        }
        if hindi && (0x58..=0x5F).contains(&o) {
            // Letters with the dot built in.
            if pending {
                word.push('a');
            }
            word.push_str(["q", "kh", "gh", "z", "r", "rh", "f", "y"][(o - 0x58) as usize]);
            pending = true;
            syllables += 1;
            i += 1;
            continue;
        }
        if let Some(v) = indic_sign(o) {
            word.push_str(v);
            pending = false;
        } else if o == 0x4D {
            // Virama: the consonant has no vowel.
            pending = false;
        } else if let Some(v) = indic_vowel(o) {
            if pending {
                word.push('a');
            }
            word.push_str(v);
            pending = false;
            syllables += 1;
        } else if matches!(o, 0x01..=0x03) {
            if pending {
                word.push('a');
                pending = false;
            }
            word.push(if o == 0x03 { 'h' } else { 'n' });
        } else if o == 0x50 {
            word.push_str("om");
        } else if (0x66..=0x6F).contains(&o) {
            word.push(char::from(b'0' + (o - 0x66) as u8));
        } else if o == 0x64 || o == 0x65 {
            word.push('.');
        }
        i += 1;
    }
    // Hindi drops the "a" at the end of words ("dil", not "dila"), and
    // lyrics write a long final vowel short ("mera", "teri").
    if pending && !(hindi && syllables > 1) && !(hindi && syllables == 1 && word.len() > 1) {
        word.push('a');
    }
    if hindi {
        if word.ends_with("aa") && word.len() > 3 {
            word.pop();
        } else if word.ends_with("ee") && word.len() > 3 {
            word.truncate(word.len() - 2);
            word.push('i');
        }
    }
    out.push_str(&word);
    i
}

// ---- Korean ---------------------------------------------------------------------

fn hangul(c: char, out: &mut String) {
    const INITIAL: [&str; 19] = ["g", "kk", "n", "d", "tt", "r", "m", "b", "pp", "s", "ss", "", "j", "jj", "ch", "k", "t", "p", "h"];
    const MEDIAL: [&str; 21] = [
        "a", "ae", "ya", "yae", "eo", "e", "yeo", "ye", "o", "wa", "wae", "oe", "yo", "u", "wo", "we", "wi", "yu", "eu", "ui", "i",
    ];
    const FINAL: [&str; 28] = [
        "", "k", "k", "k", "n", "n", "n", "t", "l", "k", "m", "l", "l", "l", "p", "l", "m", "p", "p", "t", "t", "ng", "t", "t", "k", "t", "p", "t",
    ];
    let s = c as u32 - 0xAC00;
    out.push_str(INITIAL[(s / 588) as usize]);
    out.push_str(MEDIAL[((s % 588) / 28) as usize]);
    out.push_str(FINAL[(s % 28) as usize]);
}

// ---- Japanese kana --------------------------------------------------------------

fn is_kana(c: char) -> bool {
    ('\u{3041}'..='\u{3096}').contains(&c) || ('\u{30A1}'..='\u{30FA}').contains(&c) || c == 'ー'
}

/// Katakana as the matching hiragana.
fn hira(c: char) -> char {
    if ('\u{30A1}'..='\u{30F6}').contains(&c) {
        char::from_u32(c as u32 - 0x60).unwrap_or(c)
    } else {
        c
    }
}

fn kana_syllable(c: char) -> Option<&'static str> {
    const ROWS: &str = "あいうえおかきくけこがぎぐげごさしすせそざじずぜぞたちつてとだぢづでどなにぬねのはひふへほばびぶべぼぱぴぷぺぽまみむめもやゆよらりるれろわをんゃゅょぁぃぅぇぉゎゔ";
    const ROMA: [&str; 79] = [
        "a", "i", "u", "e", "o", "ka", "ki", "ku", "ke", "ko", "ga", "gi", "gu", "ge", "go", "sa", "shi", "su", "se", "so", "za", "ji", "zu", "ze",
        "zo", "ta", "chi", "tsu", "te", "to", "da", "ji", "zu", "de", "do", "na", "ni", "nu", "ne", "no", "ha", "hi", "fu", "he", "ho", "ba", "bi",
        "bu", "be", "bo", "pa", "pi", "pu", "pe", "po", "ma", "mi", "mu", "me", "mo", "ya", "yu", "yo", "ra", "ri", "ru", "re", "ro", "wa", "wo",
        "n", "ya", "yu", "yo", "a", "i", "u", "e", "o",
    ];
    let h = hira(c);
    match h {
        'ゎ' => Some("wa"),
        'ゔ' => Some("vu"),
        _ => ROWS.chars().position(|x| x == h).and_then(|i| ROMA.get(i).copied()),
    }
}

/// One kana (with a small ya/yu/yo after it); returns where it ends.
fn kana(chars: &[char], i: usize, out: &mut String) -> usize {
    let c = hira(chars[i]);
    if c == 'ー' {
        // The long mark repeats the vowel before it.
        if let Some(v) = out.chars().last().filter(|v| "aiueo".contains(*v)) {
            out.push(v);
        }
        return i + 1;
    }
    if c == 'っ' {
        // A small tsu doubles the next consonant.
        if let Some(next) = chars.get(i + 1).and_then(|&n| kana_syllable(n)) {
            out.push(if next.starts_with("ch") { 't' } else { next.chars().next().unwrap_or('t') });
        }
        return i + 1;
    }
    let Some(syl) = kana_syllable(c) else {
        out.push(chars[i]);
        return i + 1;
    };
    let small = chars.get(i + 1).map(|&n| hira(n));
    let y = match small {
        Some('ゃ') => Some("a"),
        Some('ゅ') => Some("u"),
        Some('ょ') => Some("o"),
        _ => None,
    };
    if let (Some(v), true) = (y, syl.ends_with('i') && syl.len() >= 2) {
        let stem = &syl[..syl.len() - 1];
        if matches!(stem, "sh" | "ch" | "j") {
            out.push_str(stem);
        } else {
            out.push_str(stem);
            out.push('y');
        }
        out.push_str(v);
        return i + 2;
    }
    // ん before a vowel or y is written n'.
    out.push_str(syl);
    i + 1
}

// ---- Cyrillic and Greek ---------------------------------------------------------

fn cyrillic(c: char) -> Option<&'static str> {
    let lower = c.to_lowercase().next()?;
    let s = match lower {
        'а' => "a",
        'б' => "b",
        'в' => "v",
        'г' => "g",
        'ґ' => "g",
        'д' => "d",
        'е' => "e",
        'ё' => "yo",
        'є' => "ye",
        'ж' => "zh",
        'з' => "z",
        'и' => "i",
        'і' => "i",
        'ї' => "yi",
        'й' => "y",
        'к' => "k",
        'л' => "l",
        'м' => "m",
        'н' => "n",
        'о' => "o",
        'п' => "p",
        'р' => "r",
        'с' => "s",
        'т' => "t",
        'у' => "u",
        'ф' => "f",
        'х' => "kh",
        'ц' => "ts",
        'ч' => "ch",
        'ш' => "sh",
        'щ' => "shch",
        'ъ' | 'ь' => "",
        'ы' => "y",
        'э' => "e",
        'ю' => "yu",
        'я' => "ya",
        _ => return None,
    };
    Some(s)
}

fn greek(c: char) -> Option<&'static str> {
    let lower = c.to_lowercase().next()?;
    let s = match lower {
        'α' | 'ά' => "a",
        'β' => "v",
        'γ' => "g",
        'δ' => "d",
        'ε' | 'έ' => "e",
        'ζ' => "z",
        'η' | 'ή' => "i",
        'θ' => "th",
        'ι' | 'ί' | 'ϊ' | 'ΐ' => "i",
        'κ' => "k",
        'λ' => "l",
        'μ' => "m",
        'ν' => "n",
        'ξ' => "x",
        'ο' | 'ό' => "o",
        'π' => "p",
        'ρ' => "r",
        'σ' | 'ς' => "s",
        'τ' => "t",
        'υ' | 'ύ' | 'ϋ' | 'ΰ' => "y",
        'φ' => "f",
        'χ' => "ch",
        'ψ' => "ps",
        'ω' | 'ώ' => "o",
        _ => return None,
    };
    Some(s)
}

#[cfg(test)]
mod tests {
    use super::romanize;

    #[test]
    fn hindi() {
        assert_eq!(romanize("दिल").as_deref(), Some("Dil"));
        assert_eq!(romanize("तेरा मेरा").as_deref(), Some("Tera mera"));
        assert_eq!(romanize("प्यार").as_deref(), Some("Pyaar"));
        assert_eq!(romanize("ज़िंदगी").as_deref(), Some("Zindagi"));
    }

    #[test]
    fn telugu() {
        assert_eq!(romanize("నువ్వు నేను").as_deref(), Some("Nuvvu nenu"));
        assert_eq!(romanize("ప్రేమ").as_deref(), Some("Prema"));
    }

    #[test]
    fn others() {
        assert_eq!(romanize("사랑해").as_deref(), Some("Saranghae"));
        assert_eq!(romanize("ありがとう").as_deref(), Some("Arigatou"));
        assert_eq!(romanize("きょう").as_deref(), Some("Kyou"));
        assert_eq!(romanize("ちょっと").as_deref(), Some("Chotto"));
        assert_eq!(romanize("Привет").as_deref(), Some("Privet"));
        assert_eq!(romanize("Just English"), None);
    }
}
