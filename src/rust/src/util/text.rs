use unicode_normalization::UnicodeNormalization;

pub(crate) fn folded_alphanumeric(text: &str) -> String {
    text.nfkd()
        .flat_map(char::to_lowercase)
        .filter(|c| c.is_alphanumeric())
        .collect()
}

pub(crate) fn cross_script_key(text: &str) -> String {
    let mut result = String::new();
    for c in text.nfkd().flat_map(char::to_lowercase) {
        let mapped = match c {
            'а' => "a",
            'б' => "b",
            'в' => "v",
            'г' => "g",
            'д' => "d",
            'е' | 'э' => "e",
            'ж' => "zh",
            'з' => "z",
            'и' | 'й' => "i",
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
            'щ' => "sch",
            'ъ' | 'ь' => "",
            'ы' => "y",
            'ю' => "yu",
            'я' => "ya",
            _ => {
                if c.is_alphanumeric() {
                    result.push(c);
                }
                continue;
            }
        };
        result.push_str(mapped);
    }
    result
}

pub(crate) fn alternate_query(query: &str) -> Option<String> {
    let lower = query.trim().to_lowercase();
    if lower.chars().filter(|c| c.is_alphabetic()).count() < 2 || lower.contains("://") {
        return None;
    }
    let result = if lower.chars().any(|c| matches!(c, 'а'..='я' | 'ё')) {
        lower
            .split_whitespace()
            .map(cross_script_key)
            .collect::<Vec<_>>()
            .join(" ")
    } else if lower.is_ascii() {
        let mut input = lower.as_str();
        let mut output = String::new();
        let pairs = [
            ("shch", 'щ'),
            ("sch", 'щ'),
            ("zh", 'ж'),
            ("ch", 'ч'),
            ("sh", 'ш'),
            ("kh", 'х'),
            ("ts", 'ц'),
            ("ya", 'я'),
            ("yu", 'ю'),
            ("yo", 'ё'),
            ("iy", 'и' /* handled below */),
        ];
        while !input.is_empty() {
            if let Some(&(prefix, c)) = pairs.iter().find(|(s, _)| input.starts_with(*s)) {
                output.push(c);
                if prefix == "iy" {
                    output.push('й');
                }
                input = &input[prefix.len()..];
            } else {
                let c = input.as_bytes()[0] as char;
                output.push(if c.is_ascii_lowercase() {
                    "абцдефгхийклмнопкрстуввхыз"
                        .chars()
                        .nth((c as u8 - b'a') as usize)
                        .unwrap_or(c)
                } else {
                    c
                });
                input = &input[1..];
            }
        }
        output
    } else {
        return None;
    };
    (!result.trim().is_empty() && result != lower).then_some(result)
}

pub(crate) fn matches_query(text: &str, query: &str) -> bool {
    if text.to_lowercase().contains(query) {
        return true;
    }
    let key = cross_script_key(query);
    !key.is_empty() && cross_script_key(text).contains(&key)
}

pub(crate) fn search_variants(query: &str) -> Vec<String> {
    let query = query.trim().to_lowercase();
    let mut variants = vec![query.clone()];
    if query.contains("://") || query.starts_with("music.yandex.") || query.is_empty() {
        return variants;
    }
    const EN: &str = "`qwertyuiop[]asdfghjkl;'zxcvbnm,./";
    const RU: &str = "ёйцукенгшщзхъфывапролджэячсмитьбю.";
    let (from, to) = if query.chars().any(|c| matches!(c, 'а'..='я' | 'ё')) {
        (RU, EN)
    } else {
        (EN, RU)
    };
    let corrected = query.chars().map(|c| {
        from.chars().zip(to.chars()).find(|(key, _)| *key == c).map_or(c, |(_, mapped)| mapped)
    }).collect::<String>();
    for value in Some(corrected).into_iter().chain(alternate_query(&query)) {
        if !value.is_empty() && !variants.contains(&value) { variants.push(value); }
    }
    variants
}
