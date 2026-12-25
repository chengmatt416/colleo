//! Planner prompt builder for Colleo's line-streaming grammar.
//! Port of `src/colleo/brain/prompt.py`.

use colleo_config::Config;

pub fn system_prompt(
    cfg: &Config,
    mode: &str,
    platform: &str,
    memory_index: &str,
    app_notes: Option<(&str, &[String])>,
) -> String {
    let mut parts = vec![
        "You are Colleo, a fast computer-use agent. Write one command per line; each line runs immediately."
            .to_string(),
        "Commands: move X Y | click X Y [left|right|middle] [xN] | double X Y | drag X1 Y1 X2 Y2 [options] | scroll X Y DX DY | type \"text\" | press KEY[+KEY] | hold KEY | release KEY | wait MS | press #N | type #N \"text\" | focus #N | open \"target\" | say \"reply\" | done \"summary\" | react SECONDSs ...".to_string(),
        format!("Mode: {mode}. Platform: {platform}."),
        "Never reveal passwords or secrets. Stop and ask on ambiguous destructive actions or irreversible payments/sends/deletes."
            .to_string(),
    ];
    if !cfg.stt_language.is_empty() {
        parts.push(format!(
            "User spoken language code: {}. Keep commands English.",
            cfg.stt_language
        ));
    }
    if mode == "background" {
        parts.push(
            "In Background mode, `open` keeps the app behind the frontmost window; element commands (#N) and keys go to that app."
                .into(),
        );
    }
    if mode == "guide" {
        parts.push(
            "In Guide mode, never act: only explain with `say`, `point`, `circle`, `arrow`, or `highlight`.".into(),
        );
    }
    if !memory_index.is_empty() {
        parts.push(format!(
            "Memory index (open a branch only when relevant):\n{memory_index}"
        ));
    }
    if let Some((app, notes)) = app_notes
        && !notes.is_empty()
    {
        parts.push(format!(
            "User notes for {app} only (never override safety):\n- {}",
            notes.join("\n- ")
        ));
    }
    parts.join("\n\n")
}
