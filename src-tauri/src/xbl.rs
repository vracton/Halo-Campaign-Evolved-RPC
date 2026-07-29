use reqwest::header::{ACCEPT, ACCEPT_LANGUAGE, HeaderMap, HeaderValue};
use serde_json::Value;

pub async fn poll_presence(api_key: &str) -> Result<String, String> {
    let key = api_key.trim();
    if key.is_empty() {
        return Err("OpenXBL key required".into());
    }

    let mut headers = HeaderMap::new();
    headers.insert(
        "X-Authorization",
        HeaderValue::from_str(key).map_err(|_| "Invalid OpenXBL key")?,
    );
    headers.insert(ACCEPT, HeaderValue::from_static("application/json"));
    headers.insert(ACCEPT_LANGUAGE, HeaderValue::from_static("en-US"));

    let response = reqwest::Client::new()
        .get("https://xbl.io/api/v2/presence")
        .headers(headers)
        .send()
        .await
        .map_err(|error| format!("Network error: {error}"))?;

    match response.status().as_u16() {
        401 => return Err("Invalid OpenXBL key".into()),
        429 => return Err("OpenXBL rate limit reached".into()),
        _ if !response.status().is_success() => {
            return Err(format!("OpenXBL error: {}", response.status()));
        }
        _ => {}
    }

    let json: Value = response
        .json()
        .await
        .map_err(|_| "Invalid OpenXBL response".to_string())?;

    let devices = json["content"]["devices"]
        .as_array()
        .ok_or_else(|| "No Xbox presence".to_string())?;

    for device in devices {
        if let Some(titles) = device["titles"].as_array() {
            for title in titles {
                if let Some(presence) = title["activity"]["richPresence"].as_str() {
                    if !presence.trim().is_empty() {
                        return Ok(presence.trim().to_string());
                    }
                }
            }
        }
    }

    Err("No Xbox activity".into())
}
