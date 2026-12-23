#!/usr/bin/env python3
"""Aligns inline [tone] cues in debate script text to Whisper word timestamps.

Usage:
  debate-sync-cues.py <raw_text_file> <words_json> <audio_duration_sec> <lead_sec> <out_cues_json>
                      [--role positive|negative|mediator|audience|judge] [--enable-stamps]
"""
import argparse
import json
import os
import re
import sys

# Canonical cue categories mapped to speaker/listener anime FX, SFX, stamps, and momentum
CUE_RULES = [
    (
        ("angry", "mad", "furious", "frustrated", "shouting", "yelling", "rage", "enraged", "heated"),
        {
            "speaker_fx": "anger_vein",
            "bg_fx": "speedlines_red",
            "listener_fx": "shock",
            "sfx": "impact",
            "stamp_candidates": ["OBJECTION!", "HEATED!", "NO MERCY!"],
            "momentum": 12,
            "duration": 2.4,
        },
    ),
    (
        ("sarcastic", "sarcastically", "smug", "mischievous", "mocking", "snarky", "scoff", "scoffing", "condescending"),
        {
            "speaker_fx": "smug_glint",
            "bg_fx": "",
            "listener_fx": "sweat_drop",
            "sfx": "pop",
            "stamp_candidates": ["BURN!", "SHOTS FIRED!", "SAVAGE!"],
            "momentum": 10,
            "duration": 2.2,
        },
    ),
    (
        ("confident", "proud", "triumphant", "bold", "firmly", "assertive", "dramatic", "epic"),
        {
            "speaker_fx": "sparkle",
            "bg_fx": "speedlines_gold",
            "listener_fx": "sweat_drop",
            "sfx": "pop",
            "stamp_candidates": ["FACT CHECK!", "MIC DROP!"],
            "momentum": 10,
            "duration": 2.3,
        },
    ),
    (
        ("excited", "enthusiastic", "playful", "happy", "cheerful", "cheerfully", "energetic", "hyped"),
        {
            "speaker_fx": "sparkle",
            "bg_fx": "",
            "listener_fx": "question",
            "sfx": "whoosh",
            "stamp_candidates": [],
            "momentum": 6,
            "duration": 2.1,
        },
    ),
    (
        ("laughing", "laughs", "laugh", "chuckles", "chuckle", "giggles", "cackles", "amused"),
        {
            "speaker_fx": "laugh_burst",
            "bg_fx": "",
            "listener_fx": "anger_vein",
            "sfx": "pop",
            "stamp_candidates": ["ROASTED!"],
            "momentum": 8,
            "duration": 2.2,
        },
    ),
    (
        ("sighing", "sigh", "sighs", "tired", "deadpan", "flatly", "bored", "exasperated", "weary", "sad"),
        {
            "speaker_fx": "gloom_lines",
            "bg_fx": "",
            "listener_fx": "smug_glint",
            "sfx": "",
            "stamp_candidates": [],
            "momentum": -4,
            "duration": 2.4,
        },
    ),
    (
        ("surprised", "gasping", "gasp", "gasps", "shocked", "stunned", "disbelief", "incredulous"),
        {
            "speaker_fx": "shock",
            "bg_fx": "",
            "listener_fx": "",
            "sfx": "pop",
            "stamp_candidates": ["PLOT TWIST!"],
            "momentum": 5,
            "duration": 2.0,
        },
    ),
    (
        ("whispering", "whispers", "whisper", "conspiratorial", "softly", "quietly", "hushed"),
        {
            "speaker_fx": "whisper_hush",
            "bg_fx": "",
            "listener_fx": "question",
            "sfx": "",
            "stamp_candidates": [],
            "momentum": 4,
            "duration": 2.3,
        },
    ),
]

TAG_RE = re.compile(r"\[([^\[\]]+)\]")
WORD_RE = re.compile(r"[a-z0-9]+")


def norm_word(w):
    return "".join(WORD_RE.findall(w.lower()))


def classify_cue(raw_tag):
    cleaned = re.sub(r"[^a-z\s-]", " ", raw_tag.lower()).strip()
    if not cleaned:
        return None
    words = cleaned.split()
    for keywords, spec in CUE_RULES:
        for kw in keywords:
            if kw in words or kw in cleaned:
                return spec, kw
    return None


def parse_script_cues(raw_text):
    """Returns (cues_list, total_spoken_words)."""
    parts = TAG_RE.split(raw_text)
    cues = []
    word_cursor = 0
    spoken_tokens = []

    for i, part in enumerate(parts):
        if i % 2 == 0:
            # Spoken text chunk
            toks = [norm_word(t) for t in part.split()]
            toks = [t for t in toks if t]
            spoken_tokens.extend(toks)
            word_cursor += len(toks)
        else:
            raw_tag = part.strip()
            classified = classify_cue(raw_tag)
            if not classified:
                continue
            spec, matched_kw = classified
            # Peek ahead for anchor words
            ahead = []
            for j in range(i + 1, len(parts), 2):
                for t in parts[j].split():
                    nw = norm_word(t)
                    if nw:
                        ahead.append(nw)
                    if len(ahead) >= 4:
                        break
                if len(ahead) >= 4:
                    break
            behind = spoken_tokens[-2:] if len(spoken_tokens) >= 1 else []
            cues.append({
                "raw_tag": raw_tag,
                "cue": matched_kw,
                "word_index": word_cursor,
                "ahead": ahead,
                "behind": behind,
                "spec": spec,
            })

    return cues, max(1, len(spoken_tokens))


def align_cue_time(cue_item, total_words, whisper_words, audio_dur, lead_sec, min_word_idx):
    min_t = max(0.0, lead_sec)
    max_t = max(min_t + 0.1, audio_dur - 0.6)
    prop_ratio = cue_item["word_index"] / max(1, total_words)
    expected_t = min_t + prop_ratio * max(0.1, audio_dur - lead_sec - 0.5)

    if not whisper_words:
        return round(max(min_t, min(max_t, expected_t)), 3), min_word_idx

    wnorms = [norm_word(w.get("word", "")) for w in whisper_words]
    n_w = len(whisper_words)
    ahead = [a for a in cue_item["ahead"] if len(a) >= 2] or cue_item["ahead"]
    behind = [b for b in cue_item["behind"] if len(b) >= 2] or cue_item["behind"]

    best_idx = -1
    best_score = -1e9
    expected_w_idx = int(round(prop_ratio * max(0, n_w - 1)))

    for idx in range(min_word_idx, n_w):
        score = 0.0
        if ahead:
            # Exact/prefix match at idx strongly rewarded
            window = wnorms[idx:idx + len(ahead) + 1]
            for pos, tok in enumerate(ahead):
                if pos < len(window) and window[pos] == tok:
                    score += 3.5 if pos == 0 else 2.2
                elif tok in window:
                    score += 1.4
        if behind and idx > 0:
            prev_win = wnorms[max(0, idx - len(behind) - 1):idx]
            for tok in behind:
                if tok in prev_win:
                    score += 0.9

        # Distance penalty gently biases toward proportional location
        dist = abs(idx - expected_w_idx) / max(1, n_w)
        score -= dist * 2.5

        if score > best_score:
            best_score = score
            best_idx = idx

    if best_idx >= 0 and best_score >= 1.2:
        t = float(whisper_words[best_idx].get("start", expected_t))
        return round(max(min_t, min(max_t, t)), 3), best_idx + 1

    return round(max(min_t, min(max_t, expected_t)), 3), min_word_idx


def main():
    parser = argparse.ArgumentParser(description="Align debate [tone] cues to audio word timestamps.")
    parser.add_argument("raw_text_file")
    parser.add_argument("words_json")
    parser.add_argument("audio_duration_sec", type=float)
    parser.add_argument("lead_sec", type=float)
    parser.add_argument("out_cues_json")
    parser.add_argument("--role", default="positive", choices=["positive", "negative", "mediator", "audience", "judge"])
    parser.add_argument("--enable-stamps", action="store_true")
    args = parser.parse_args()

    raw_text = ""
    if os.path.isfile(args.raw_text_file):
        with open(args.raw_text_file, encoding="utf-8", errors="ignore") as f:
            raw_text = f.read()

    whisper_words = []
    if args.words_json and os.path.isfile(args.words_json):
        try:
            with open(args.words_json, encoding="utf-8") as wf:
                payload = json.load(wf)
            if isinstance(payload, dict):
                whisper_words = payload.get("words", []) or []
            elif isinstance(payload, list):
                whisper_words = payload
        except Exception:
            whisper_words = []

    raw_cues, total_words = parse_script_cues(raw_text)
    events = []
    min_word_idx = 0
    last_fx_time = -999.0
    last_stamp_time = -999.0
    stamps_used = 0
    net_momentum = 0
    is_debater = args.role in ("positive", "negative")

    for idx_c, item in enumerate(raw_cues):
        t, min_word_idx = align_cue_time(
            item, total_words, whisper_words, args.audio_duration_sec, args.lead_sec, min_word_idx
        )
        # Keep FX readable and avoid visual clutter
        if t - last_fx_time < 1.8:
            continue
        spec = item["spec"]
        dur = min(spec["duration"], max(1.0, args.audio_duration_sec - t - 0.15))
        if dur < 0.7:
            continue

        stamp_text = ""
        if (
            args.enable_stamps
            and is_debater
            and spec["stamp_candidates"]
            and stamps_used < 1
            and (t - last_stamp_time) >= 6.0
        ):
            # Deterministic varied choice per segment
            cands = spec["stamp_candidates"]
            pick_seed = sum(ord(ch) for ch in args.raw_text_file) + idx_c
            stamp_text = cands[pick_seed % len(cands)]
            stamps_used += 1
            last_stamp_time = t

        listener_fx = spec["listener_fx"] if is_debater else ""
        listener_t = round(min(args.audio_duration_sec - 0.8, t + 0.35), 3) if listener_fx else 0.0
        listener_dur = round(min(2.1, max(0.8, args.audio_duration_sec - listener_t - 0.15)), 3) if listener_fx else 0.0

        events.append({
            "time": t,
            "duration": round(dur, 3),
            "cue": item["cue"],
            "raw_tag": item["raw_tag"],
            "speaker_fx": spec["speaker_fx"],
            "bg_fx": spec["bg_fx"] if is_debater else "",
            "listener_fx": listener_fx,
            "listener_time": listener_t,
            "listener_duration": listener_dur,
            "stamp": stamp_text,
            "sfx": spec["sfx"],
        })
        last_fx_time = t
        if is_debater:
            net_momentum += int(spec["momentum"])

    # Clamp per-segment momentum swing so tug-of-war stays dynamic
    net_momentum = max(-18, min(18, net_momentum))

    out_payload = {
        "role": args.role,
        "net_momentum": net_momentum,
        "events": events,
    }
    os.makedirs(os.path.dirname(os.path.abspath(args.out_cues_json)), exist_ok=True)
    with open(args.out_cues_json, "w", encoding="utf-8") as outf:
        json.dump(out_payload, outf, indent=2)


if __name__ == "__main__":
    main()
