//! Public Genius search and song pages. Genius supplies no timing data.
use super::{clean_artist, clean_title, string_similarity};
use crate::lyrics::{CLIENT, ParsedLine, lrc};
use crate::util::text::{cross_script_key, folded_alphanumeric};
use flutter_rust_bridge::DartFnFuture;
use reqwest::{StatusCode, Url, header::HeaderMap};
use scraper::{Html, Selector};
use serde_json::Value;
use std::time::Duration;

pub(crate) type BrowserFetch<'a> =
    dyn Fn(String) -> DartFnFuture<Option<String>> + Send + Sync + 'a;

fn has_cyrillic(text: &str) -> bool {
    text.chars().any(|c| ('\u{0400}'..='\u{04ff}').contains(&c))
}

fn romanized_query(text: &str) -> String {
    if !has_cyrillic(text) {
        return text.to_owned();
    }
    text.split_whitespace()
        .map(cross_script_key)
        .filter(|word| !word.is_empty())
        .collect::<Vec<_>>()
        .join(" ")
}

fn name_score(reference: &str, candidate: &str, allow_fuzzy: bool) -> f64 {
    let folded = folded_alphanumeric(reference);
    if folded.is_empty() {
        return 0.0;
    }
    if folded == folded_alphanumeric(candidate) {
        return 1.0;
    }
    if has_cyrillic(reference) != has_cyrillic(candidate)
        && cross_script_key(reference) == cross_script_key(candidate)
    {
        return 0.95;
    }
    if allow_fuzzy {
        return string_similarity(reference, candidate);
    }
    0.0
}

fn choose_url(data: &Value, title: &str, artist: &str, allow_fuzzy_title: bool) -> Option<String> {
    data["response"]["sections"]
        .as_array()?
        .iter()
        .filter(|section| section["type"] == "song" || section["type"] == "top_hit")
        .flat_map(|section| section["hits"].as_array().into_iter().flatten())
        .filter_map(|hit| {
            let song = &hit["result"];
            let raw_name = song["title"].as_str()?;
            let name = clean_title(raw_name);
            let mut title_score = name_score(title, &name, allow_fuzzy_title);
            for alternative in name.split(['(', ')', '[', ']']) {
                title_score = title_score.max(0.9 * name_score(title, alternative.trim(), false));
            }
            let credits = std::iter::once(&song["primary_artist"]).chain(
                ["primary_artists", "featured_artists"]
                    .into_iter()
                    .flat_map(|key| song[key].as_array().into_iter().flatten()),
            );
            let artist_score = credits
                .filter_map(|credit| credit["name"].as_str())
                .map(|name| {
                    name_score(artist, name, false).max(name_score(
                        artist,
                        &clean_artist(name),
                        false,
                    ))
                })
                .fold(0.0, f64::max);
            if title_score < 0.7 || artist_score == 0.0 {
                return None;
            }
            let url = reqwest::Url::parse(song["url"].as_str()?).ok()?;
            if url.scheme() != "https"
                || url.host_str() != Some("genius.com")
                || !url.path().ends_with("-lyrics")
            {
                return None;
            }
            let literal_title_score = name_score(title, raw_name, false);
            Some((
                title_score + artist_score,
                literal_title_score,
                url.to_string(),
            ))
        })
        .min_by(|a, b| b.0.total_cmp(&a.0).then_with(|| b.1.total_cmp(&a.1)))
        .map(|(_, _, url)| url)
}

fn parse_html(html: &str) -> Option<Vec<ParsedLine>> {
    let document = Html::parse_document(html);
    let selector = Selector::parse("[data-lyrics-container=\"true\"]").ok()?;
    let mut text = String::new();
    for container in document.select(&selector) {
        for node in container.descendants() {
            if node.ancestors().any(|parent| {
                parent.value().as_element().is_some_and(|e| {
                    e.attr("data-exclude-from-selection") == Some("true")
                        || matches!(e.name(), "script" | "style")
                })
            }) {
                continue;
            }
            if let Some(value) = node.value().as_text() {
                text.push_str(value);
            }
            if node.value().as_element().is_some_and(|e| e.name() == "br") {
                text.push('\n');
            }
        }
        text.push('\n');
    }
    let lines = lrc::parse(&text);
    (!lines.is_empty()).then_some(lines)
}

fn browser_challenge(status: StatusCode, headers: &HeaderMap) -> bool {
    status == StatusCode::FORBIDDEN
        && headers
            .get("cf-mitigated")
            .is_some_and(|value| value == "challenge")
}

async fn request(
    url: Url,
    timeout: Duration,
    stage: &str,
    browser: Option<&BrowserFetch<'_>>,
) -> Option<String> {
    let response = CLIENT.get(url.clone()).timeout(timeout).send().await;
    if let (Ok(response), Some(browser)) = (&response, browser) {
        if browser_challenge(response.status(), response.headers()) {
            let result = browser(url.into()).await;
            tracing::debug!(
                stage,
                loaded = result.is_some(),
                "Genius browser request finished"
            );
            return result;
        }
    }
    match response.and_then(reqwest::Response::error_for_status) {
        Ok(response) => response.text().await.ok(),
        Err(error) => {
            tracing::warn!(stage, status = ?error.status(), "Genius lyrics request failed");
            None
        }
    }
}

async fn search_songs(
    title: &str,
    artist: &str,
    browser: Option<&BrowserFetch<'_>>,
) -> Option<Value> {
    let query = format!("{artist} {title}");
    let mut url = Url::parse("https://genius.com/api/search/multi").ok()?;
    url.query_pairs_mut()
        .append_pair("q", &query)
        .append_pair("per_page", "5");
    let body = request(url, Duration::from_secs(3), "search", browser).await?;
    serde_json::from_str(&body).ok()
}

fn english_title(data: &Value, original: &str) -> Option<String> {
    if data["responseStatus"].as_u64() != Some(200) {
        return None;
    }
    let title = data["responseData"]["translatedText"].as_str()?.trim();
    (title.chars().any(|c| c.is_ascii_alphabetic())
        && !has_cyrillic(title)
        && folded_alphanumeric(title) != folded_alphanumeric(original))
    .then(|| title.to_owned())
}

async fn translate_title(title: &str) -> Option<String> {
    if !has_cyrillic(title) || title.len() > 500 {
        return None;
    }
    // Send only the title. The artist is used exclusively for Genius search.
    let data: Value = CLIENT
        .get("https://api.mymemory.translated.net/get")
        .query(&[("q", title), ("langpair", "ru|en")])
        .timeout(Duration::from_secs(2))
        .send()
        .await
        .ok()?
        .error_for_status()
        .ok()?
        .json()
        .await
        .ok()?;
    english_title(&data, title)
}

async fn find_song_url(
    title: &str,
    artist: &str,
    browser: Option<&BrowserFetch<'_>>,
) -> Option<String> {
    let data = search_songs(title, artist, browser).await?;
    if let Some(url) = choose_url(&data, title, artist, true) {
        return Some(url);
    }

    let latin_title = romanized_query(title);
    let latin_artist = romanized_query(artist);
    let romanized = async {
        if latin_title == title && latin_artist == artist {
            return None;
        }
        let data = search_songs(&latin_title, &latin_artist, browser).await?;
        choose_url(&data, title, artist, false)
    };
    let translated = async {
        let translated = translate_title(title).await?;
        if folded_alphanumeric(&translated) == folded_alphanumeric(&latin_title) {
            return None;
        }
        let data = search_songs(&translated, &latin_artist, browser).await?;
        choose_url(&data, &translated, artist, false)
    };
    let (romanized, translated) = tokio::join!(romanized, translated);
    romanized.or(translated)
}

pub(crate) async fn get_lyrics(
    title: &str,
    artist: &str,
    browser: Option<&BrowserFetch<'_>>,
) -> Option<Vec<ParsedLine>> {
    let title = clean_title(title);
    let artist = clean_artist(artist);
    if title.is_empty() || artist.is_empty() {
        return None;
    }
    let url = Url::parse(&find_song_url(&title, &artist, browser).await?).ok()?;
    let html = request(url, Duration::from_secs(8), "song page", browser).await?;
    parse_html(&html)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn retries_only_browser_challenges() {
        let mut headers = HeaderMap::new();
        assert!(!browser_challenge(StatusCode::FORBIDDEN, &headers));
        headers.insert("cf-mitigated", "challenge".parse().unwrap());
        assert!(browser_challenge(StatusCode::FORBIDDEN, &headers));
        assert!(!browser_challenge(StatusCode::NOT_FOUND, &headers));
    }

    #[test]
    fn matches_translated_titles_with_the_same_artist() {
        let translation =
            serde_json::json!({"responseStatus":200,"responseData":{"translatedText":"knees"}});
        let data = serde_json::json!({"response":{"sections":[{"type":"song","hits":[
            {"result":{"title":"Knees","primary_artist":{"name":"Vanessa Mdee"},"url":"https://genius.com/wrong-artist-lyrics"}},
            {"result":{"title":"On my knees","primary_artist":{"name":"M’Dee"},"url":"https://genius.com/wrong-song-lyrics"}},
            {"result":{"title":"Knees","primary_artist":{"name":"M’Dee"},"url":"https://genius.com/matching-song-lyrics"}}
        ]}]}});
        assert!(choose_url(&data, "колени", "M'Dee", true).is_none());
        let translated = english_title(&translation, "колени").unwrap();
        assert_eq!(
            choose_url(&data, &translated, "M'Dee", false).as_deref(),
            Some("https://genius.com/matching-song-lyrics")
        );
        assert!(english_title(&serde_json::json!({"responseStatus":429}), "колени").is_none());
    }

    #[test]
    fn matches_romanized_titles_and_artist_credits() {
        let data = serde_json::json!({"response":{"sections":[{"type":"song","hits":[
            {"result":{"title":"Gruppa krovi","primary_artist":{"name":"Kino"},"url":"https://genius.com/matching-song-lyrics"}}
        ]}]}});
        assert_eq!(romanized_query("Группа крови"), "gruppa krovi");
        assert_eq!(
            choose_url(&data, "Группа крови", "Кино", false).as_deref(),
            Some("https://genius.com/matching-song-lyrics")
        );
    }

    #[test]
    fn preserves_breaks_inline_links_and_skips_headers() {
        let html = r#"<div>Advertisement</div><div data-lyrics-container="true">
          <div data-exclude-from-selection="true">Contributors</div>First <a>line</a><br/>Second &amp; third
          </div><div data-lyrics-container="true">Last line</div>"#;
        let lines = parse_html(html).unwrap();
        assert_eq!(
            lines.iter().map(|l| l.text.as_str()).collect::<Vec<_>>(),
            vec!["First line", "Second & third", "Last line"]
        );
        assert!(lines.iter().all(|line| line.start < 0.0));
        assert!(parse_html("<h1>Access denied</h1>").is_none());
    }
    #[test]
    fn rejects_wrong_artist_and_external_urls() {
        let data = serde_json::json!({"response":{"sections":[{"type":"song","hits":[
            {"result":{"title":"Believer","primary_artist":{"name":"Wrong Band"},"url":"https://genius.com/wrong-lyrics"}},
            {"result":{"title":"Believer","primary_artist":{"name":"Imagine Dragons"},"url":"https://example.com/fake-lyrics"}},
            {"result":{"title":"Believer","primary_artist":{"name":"Imagine Dragons"},"url":"https://genius.com/Imagine-dragons-believer-lyrics"}},
            {"result":{"title":"Believer (Kaskade Remix)","primary_artist":{"name":"Imagine Dragons"},"url":"https://genius.com/remix-lyrics"}}
        ]}]}});
        assert_eq!(
            choose_url(&data, "Believer", "Imagine Dragons", true).as_deref(),
            Some("https://genius.com/Imagine-dragons-believer-lyrics")
        );
    }
}
