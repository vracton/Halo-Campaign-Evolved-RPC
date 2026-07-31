#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

mod weapons;
mod xbl;

use discord_rich_presence::{DiscordIpc, DiscordIpcClient, activity};
use serde::{Deserialize, Serialize};
use std::path::PathBuf;
use std::sync::{
    Arc, Mutex,
    atomic::{AtomicBool, Ordering},
};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};
use sysinfo::System;
use tauri::menu::{Menu, MenuItem};
use tauri::tray::{MouseButton, MouseButtonState, TrayIconBuilder, TrayIconEvent};
use tauri::{Emitter, Manager};
use tokio::sync::Notify;
use weapons::WeaponKind;

const APP_NAME: &str = "Halo: Campaign Evolved";
const APPLICATION_ID: &str = "1531804156933963989";
const GAME_PROCESS: &str = "HaloCampaignEvolved.exe";
const TELEMETRY_VERSION: u32 = 2;
const TELEMETRY_MAX_AGE_MS: u64 = 4_000;
const INSTALL_URL: &str = "https://github.com/vracton/Halo-Campaign-Evolved-RPC/releases";

#[derive(Clone, Debug, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
struct TelemetryState {
    version: u32,
    updated_at: u64,
    mission: Option<String>,
    chapter: Option<String>,
    objective: Option<String>,
    primary_weapon_id: Option<String>,
    difficulty: Option<String>,
}

#[derive(Clone, Debug, Default)]
struct TelemetrySnapshot {
    detected: bool,
    incompatible: bool,
    state: Option<TelemetryState>,
}

#[derive(Clone, Debug, Default, Serialize)]
#[serde(rename_all = "camelCase")]
struct StatusPayload {
    game_running: bool,
    xbl_status: String,
    telemetry_detected: bool,
    telemetry_incompatible: bool,
    telemetry_directory_exists: bool,
    broadcasting: bool,
    presence_details: String,
    presence_state: String,
}

struct AppState {
    api_key: Arc<Mutex<String>>,
    extra_info_enabled: Arc<AtomicBool>,
    minimize_on_close: AtomicBool,
    status: Arc<Mutex<StatusPayload>>,
    refresh: Arc<Notify>,
}

struct DiscordService {
    client: DiscordIpcClient,
    start_time: i64,
}

impl DiscordService {
    fn connect(start_time: i64) -> Result<Self, String> {
        let mut client =
            DiscordIpcClient::new(APPLICATION_ID).map_err(|error| error.to_string())?;
        client.connect().map_err(|error| error.to_string())?;
        Ok(Self { client, start_time })
    }

    fn update(&mut self, details: &str, state: Option<&str>, large_text: &str) {
        let assets = activity::Assets::new()
            .large_image("icon")
            .large_text(large_text);
        let mut payload = activity::Activity::new()
            .details(details)
            .timestamps(activity::Timestamps::new().start(self.start_time))
            .assets(assets);

        if let Some(state) = state.filter(|value| !value.is_empty()) {
            payload = payload.state(state);
        }

        let _ = self.client.set_activity(payload);
    }

    fn disconnect(mut self) {
        let _ = self.client.clear_activity();
        let _ = self.client.close();
    }
}

#[tauri::command]
fn update_settings(
    api_key: String,
    extra_info_enabled: bool,
    minimize_on_close: bool,
    state: tauri::State<'_, AppState>,
) {
    *state.api_key.lock().unwrap() = api_key;
    state
        .extra_info_enabled
        .store(extra_info_enabled, Ordering::Relaxed);
    state
        .minimize_on_close
        .store(minimize_on_close, Ordering::Relaxed);
    state.refresh.notify_one();
}

#[tauri::command]
fn get_status(state: tauri::State<'_, AppState>) -> StatusPayload {
    state.status.lock().unwrap().clone()
}

#[tauri::command]
fn open_install_page() {
    #[cfg(target_os = "windows")]
    {
        use std::os::windows::process::CommandExt;
        let _ = std::process::Command::new("explorer.exe")
            .arg(INSTALL_URL)
            .creation_flags(0x08000000)
            .spawn();
    }
}

fn telemetry_path() -> Option<PathBuf> {
    std::env::var_os("LOCALAPPDATA")
        .map(PathBuf::from)
        .map(|path| path.join("HaloCAERPC").join("state.json"))
}

fn telemetry_directory_exists() -> bool {
    telemetry_path()
        .and_then(|path| path.parent().map(PathBuf::from))
        .is_some_and(|path| path.is_dir())
}

fn now_ms() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_millis() as u64
}

fn read_telemetry() -> TelemetrySnapshot {
    let Some(path) = telemetry_path() else {
        return TelemetrySnapshot::default();
    };
    let Ok(json) = std::fs::read_to_string(path) else {
        return TelemetrySnapshot::default();
    };
    let Ok(state) = serde_json::from_str::<TelemetryState>(&json) else {
        return TelemetrySnapshot::default();
    };

    let age = now_ms().saturating_sub(state.updated_at);
    let fresh = age <= TELEMETRY_MAX_AGE_MS;
    TelemetrySnapshot {
        detected: fresh && state.version == TELEMETRY_VERSION,
        incompatible: fresh && state.version != TELEMETRY_VERSION,
        state: Some(state),
    }
}

fn mission_from_xbl(presence: &str) -> Option<String> {
    let trimmed = presence.trim();
    if trimmed.is_empty() {
        return None;
    }
    if let Some((_, mission)) = trimmed.split_once(" - ") {
        let mission = mission.trim();
        return (!mission.is_empty()).then(|| mission.to_string());
    }
    Some(trimmed.to_string())
}

fn optional_text(value: &Option<String>) -> Option<&str> {
    value
        .as_deref()
        .map(str::trim)
        .filter(|value| !value.is_empty())
}

fn activity_state(weapon_id: Option<&str>) -> Option<String> {
    let weapon_id = weapon_id?;
    let (name, kind) = weapons::lookup(weapon_id)?;
    if name == "Unarmed" {
        Some("Unarmed".into())
    } else if kind == WeaponKind::VehicleOrTurret {
        Some(format!("Operating {name}"))
    } else {
        Some(format!("Using {name}"))
    }
}

fn presence_details(
    game_running: bool,
    xbl_in_menus: bool,
    extra_active: bool,
    telemetry_mission: Option<&str>,
    telemetry_chapter: Option<&str>,
    xbl_mission: Option<&str>,
) -> Option<String> {
    if xbl_in_menus || (game_running && telemetry_mission.is_none() && xbl_mission.is_none()) {
        Some("In Menus".to_string())
    } else if extra_active {
        telemetry_mission.or(xbl_mission).map(|mission| {
            telemetry_chapter
                .map(|chapter| format!("{mission} - {chapter}"))
                .unwrap_or_else(|| mission.to_string())
        })
    } else {
        xbl_mission.map(str::to_string)
    }
}

fn create_tray(app: &tauri::App) -> Result<(), Box<dyn std::error::Error>> {
    let settings = MenuItem::with_id(app, "settings", "Settings", true, None::<&str>)?;
    let quit = MenuItem::with_id(app, "quit", "Quit", true, None::<&str>)?;
    let menu = Menu::with_items(app, &[&settings, &quit])?;

    let mut builder = TrayIconBuilder::new()
        .menu(&menu)
        .tooltip(APP_NAME)
        .on_menu_event(|app, event| match event.id.as_ref() {
            "settings" => {
                if let Some(window) = app.get_webview_window("main") {
                    let _ = window.show();
                    let _ = window.set_focus();
                }
            }
            "quit" => app.exit(0),
            _ => {}
        })
        .on_tray_icon_event(|tray, event| {
            if let TrayIconEvent::Click {
                button: MouseButton::Left,
                button_state: MouseButtonState::Up,
                ..
            } = event
            {
                if let Some(window) = tray.app_handle().get_webview_window("main") {
                    let _ = window.show();
                    let _ = window.set_focus();
                }
            }
        });

    if let Some(icon) = app.default_window_icon() {
        builder = builder.icon(icon.clone());
    }
    builder.build(app)?;
    Ok(())
}

fn main() {
    tauri::Builder::default()
        .setup(|app| {
            create_tray(app)?;

            let api_key = Arc::new(Mutex::new(String::new()));
            let extra_info_enabled = Arc::new(AtomicBool::new(true));
            let status = Arc::new(Mutex::new(StatusPayload::default()));
            let refresh = Arc::new(Notify::new());

            app.manage(AppState {
                api_key: api_key.clone(),
                extra_info_enabled: extra_info_enabled.clone(),
                minimize_on_close: AtomicBool::new(true),
                status: status.clone(),
                refresh: refresh.clone(),
            });

            let app_handle = app.handle().clone();
            tauri::async_runtime::spawn(async move {
                let mut system = System::new();
                let mut discord: Option<DiscordService> = None;
                let mut game_was_running = false;
                let mut xbl_presence: Option<String> = None;
                let mut xbl_status = "OpenXBL key required".to_string();
                let mut last_xbl_poll = Instant::now()
                    .checked_sub(Duration::from_secs(30))
                    .unwrap_or_else(Instant::now);
                let mut last_discord_attempt = Instant::now()
                    .checked_sub(Duration::from_secs(10))
                    .unwrap_or_else(Instant::now);
                let mut last_key = String::new();

                loop {
                    system.refresh_processes();
                    let game_process = system
                        .processes()
                        .values()
                        .find(|process| process.name().eq_ignore_ascii_case(GAME_PROCESS));
                    let game_running = game_process.is_some();

                    if game_running && !game_was_running {
                        let process_start = game_process
                            .map(|process| process.start_time() as i64)
                            .filter(|value| *value > 0)
                            .unwrap_or_else(|| (now_ms() / 1000) as i64);
                        discord = DiscordService::connect(process_start).ok();
                        last_discord_attempt = Instant::now();
                        last_xbl_poll = Instant::now()
                            .checked_sub(Duration::from_secs(30))
                            .unwrap_or_else(Instant::now);
                    } else if !game_running && game_was_running {
                        if let Some(service) = discord.take() {
                            service.disconnect();
                        }
                        xbl_presence = None;
                    }
                    game_was_running = game_running;

                    if game_running
                        && discord.is_none()
                        && last_discord_attempt.elapsed() >= Duration::from_secs(5)
                    {
                        let process_start = game_process
                            .map(|process| process.start_time() as i64)
                            .filter(|value| *value > 0)
                            .unwrap_or_else(|| (now_ms() / 1000) as i64);
                        discord = DiscordService::connect(process_start).ok();
                        last_discord_attempt = Instant::now();
                    }

                    let key = api_key.lock().unwrap().clone();
                    if key != last_key {
                        last_key = key.clone();
                        last_xbl_poll = Instant::now()
                            .checked_sub(Duration::from_secs(30))
                            .unwrap_or_else(Instant::now);
                    }

                    if game_running
                        && !key.trim().is_empty()
                        && last_xbl_poll.elapsed() >= Duration::from_secs(25)
                    {
                        match xbl::poll_presence(&key).await {
                            Ok(presence) => {
                                xbl_status = presence.clone();
                                xbl_presence = Some(presence);
                            }
                            Err(error) => {
                                xbl_status = error;
                                xbl_presence = None;
                            }
                        }
                        last_xbl_poll = Instant::now();
                    } else if key.trim().is_empty() {
                        xbl_status = "OpenXBL key required".into();
                        xbl_presence = None;
                    }

                    let telemetry = read_telemetry();
                    let extra_enabled = extra_info_enabled.load(Ordering::Relaxed);
                    let extra_active = extra_enabled && telemetry.detected;
                    let in_menus = xbl_presence
                        .as_deref()
                        .is_some_and(|value| value.eq_ignore_ascii_case("in menus"));

                    let telemetry_state = telemetry.state.as_ref();
                    let xbl_mission = xbl_presence.as_deref().and_then(mission_from_xbl);
                    let telemetry_mission =
                        telemetry_state.and_then(|state| optional_text(&state.mission));
                    let telemetry_chapter =
                        telemetry_state.and_then(|state| optional_text(&state.chapter));

                    let show_menus = in_menus
                        || (game_running && telemetry_mission.is_none() && xbl_mission.is_none());
                    let details = presence_details(
                        game_running,
                        in_menus,
                        extra_active,
                        telemetry_mission,
                        telemetry_chapter,
                        xbl_mission.as_deref(),
                    );

                    let rich_state = if extra_active && !show_menus {
                        telemetry_state
                            .and_then(|state| optional_text(&state.primary_weapon_id))
                            .and_then(|id| activity_state(Some(id)))
                    } else {
                        None
                    };

                    let large_text = if extra_active && !show_menus {
                        telemetry_state
                            .and_then(|state| optional_text(&state.objective))
                            .unwrap_or(APP_NAME)
                    } else {
                        APP_NAME
                    };

                    let broadcasting = game_running && details.is_some() && discord.is_some();
                    if let (Some(service), Some(details)) = (discord.as_mut(), details.as_deref()) {
                        service.update(details, rich_state.as_deref(), large_text);
                    }

                    let payload = StatusPayload {
                        game_running,
                        xbl_status: if game_running {
                            xbl_status.clone()
                        } else if key.trim().is_empty() {
                            "OpenXBL key required".into()
                        } else {
                            "Waiting for game".into()
                        },
                        telemetry_detected: telemetry.detected,
                        telemetry_incompatible: telemetry.incompatible,
                        telemetry_directory_exists: telemetry_directory_exists(),
                        broadcasting,
                        presence_details: details.unwrap_or_default(),
                        presence_state: rich_state.unwrap_or_default(),
                    };
                    *status.lock().unwrap() = payload.clone();
                    let _ = app_handle.emit("status_update", payload);

                    tokio::select! {
                        _ = tokio::time::sleep(Duration::from_secs(1)) => {}
                        _ = refresh.notified() => {}
                    }
                }
            });

            Ok(())
        })
        .on_window_event(|window, event| {
            if let tauri::WindowEvent::CloseRequested { api, .. } = event {
                let state = window.state::<AppState>();
                if state.minimize_on_close.load(Ordering::Relaxed) {
                    api.prevent_close();
                    let _ = window.hide();
                } else {
                    window.app_handle().exit(0);
                }
            }
        })
        .invoke_handler(tauri::generate_handler![
            update_settings,
            get_status,
            open_install_page
        ])
        .run(tauri::generate_context!())
        .expect("error while running Halo Campaign Evolved RPC");
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn extracts_any_prefixed_mission() {
        assert_eq!(
            mission_from_xbl("Campaign - Truth and Reconciliation"),
            Some("Truth and Reconciliation".into())
        );
        assert_eq!(
            mission_from_xbl("Bonus - A new mission"),
            Some("A new mission".into())
        );
    }

    #[test]
    fn formats_activity_types() {
        assert_eq!(
            activity_state(Some("BP_ShadeTurretWeaponActor_C")),
            Some("Operating Shade Turret".into())
        );
        assert_eq!(
            activity_state(Some("BP_Needler_WeaponActor_C")),
            Some("Using Needler".into())
        );
        assert_eq!(
            activity_state(Some("BP_Unarmed_WeaponActor_C")),
            Some("Unarmed".into())
        );
    }

    #[test]
    fn uses_menu_presence_while_game_has_no_activity() {
        assert_eq!(
            presence_details(true, false, true, None, None, None),
            Some("In Menus".into())
        );
        assert_eq!(presence_details(false, false, true, None, None, None), None);
    }

    #[test]
    fn appends_chapter_to_mission_details() {
        assert_eq!(
            presence_details(
                true,
                false,
                true,
                Some("Halo"),
                Some("Flawless Cowboy"),
                None,
            ),
            Some("Halo - Flawless Cowboy".into())
        );
        assert_eq!(
            presence_details(true, false, true, Some("Halo"), None, None),
            Some("Halo".into())
        );
    }
}
