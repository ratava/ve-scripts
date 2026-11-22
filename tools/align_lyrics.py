"""Time known lyrics against a vocal stem and write an SRT.

Qwen3-ASR transcribes the stem with word timestamps (Qwen3-ForcedAligner, in chunks of up
to 3 minutes cut at quiet points). The recognised words are then matched to the lyrics
file, so the subtitle text always comes from the lyrics and the timing from where the
words were actually heard. Lyric lines with no matched words get times interpolated
from their neighbours; such lines in parentheses (stage directions like "(chanted)")
are dropped instead.

Called by Make-Srt.ps1; can also be run directly:

    python align_lyrics.py vocals.wav lyrics.txt out.srt --language English
"""
import argparse
import difflib
import json
import re
import sys
import unicodedata


def norm(s):
    """Lower-case letters and digits only."""
    s = unicodedata.normalize("NFKC", s).lower()
    return "".join(ch for ch in s if ch.isalnum())


def words_of(s):
    return [w for w in (norm(t) for t in re.split(r"[\s\-–—/]+", s)) if w]


def read_lyrics(path, drop_parens=False):
    """Returns [(line, stanza_no)]. Suno tags in [ ] or { } are removed wherever they
    appear; blank lines and tag-only lines start a new stanza."""
    lines, stanza = [], 0
    with open(path, encoding="utf-8-sig") as f:
        for raw in f:
            line = re.sub(r"\[[^\]]*\]|\{[^}]*\}", "", raw)
            if drop_parens:
                line = re.sub(r"\([^)]*\)", "", line)
            line = re.sub(r"\s{2,}", " ", line).strip()
            if norm(line):
                lines.append((line, stanza))
            elif lines and lines[-1][1] == stanza:
                stanza += 1
    return lines


def srt_time(t):
    ms = max(0, int(round(t * 1000)))
    h, ms = divmod(ms, 3600000)
    m, ms = divmod(ms, 60000)
    s, ms = divmod(ms, 1000)
    return f"{h:02}:{m:02}:{s:02},{ms:03}"


def time_lines(lines, asr_words):
    """Match recognised words to lyric words; returns per line [start, end] or None,
    plus the share of lyric words matched."""
    lyr_words, lyr_line = [], []
    for i, (line, _) in enumerate(lines):
        for w in words_of(line):
            lyr_words.append(w)
            lyr_line.append(i)
    asr_tokens = [norm(w["text"]) for w in asr_words]

    sm = difflib.SequenceMatcher(None, lyr_words, asr_tokens, autojunk=False)
    spans = [None] * len(lines)
    matched = 0
    for a, b, size in sm.get_matching_blocks():
        for k in range(size):
            li = lyr_line[a + k]
            w = asr_words[b + k]
            matched += 1
            if spans[li] is None:
                spans[li] = [w["start"], w["end"]]
            else:
                spans[li][0] = min(spans[li][0], w["start"])
                spans[li][1] = max(spans[li][1], w["end"])
    return spans, matched / max(1, len(lyr_words))


def fill_gaps(lines, spans):
    """Interpolate unmatched lines between matched neighbours (by word count).
    Unmatched lines wholly in parentheses are dropped (returned as None)."""
    out = list(spans)
    n = len(lines)
    i = 0
    while i < n:
        if out[i] is not None:
            i += 1
            continue
        j = i
        while j < n and out[j] is None:
            j += 1
        prev_end = out[i - 1][1] if i > 0 else None
        next_start = out[j][0] if j < n else None
        keep = [k for k in range(i, j) if not re.fullmatch(r"\(.*\)", lines[k][0])]
        if keep and prev_end is not None and next_start is not None and next_start > prev_end:
            weights = [max(1, len(words_of(lines[k][0]))) for k in keep]
            total = sum(weights)
            t = prev_end
            for k, wgt in zip(keep, weights):
                d = (next_start - prev_end) * wgt / total
                out[k] = [t, t + d, "interpolated"]
                t += d
        i = j
    return out


def build_cues(lines, spans, lines_per_cue, max_gap):
    cues, cur = [], None
    for (text, stanza), span in zip(lines, spans):
        if span is None:
            continue
        if (cur and len(cur["lines"]) < lines_per_cue and cur["stanza"] == stanza
                and span[0] - cur["end"] <= max_gap):
            cur["lines"].append(text)
            cur["end"] = max(cur["end"], span[1])
            continue
        cur = {"start": span[0], "end": span[1], "lines": [text], "stanza": stanza}
        cues.append(cur)
    return cues


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("audio")
    ap.add_argument("lyrics")
    ap.add_argument("output")
    ap.add_argument("--language", default="English")
    ap.add_argument("--device", default="cpu", help="cpu or xpu (Intel GPU, needs the XPU build of PyTorch)")
    ap.add_argument("--asr-model", default="Qwen/Qwen3-ASR-1.7B")
    ap.add_argument("--aligner-model", default="Qwen/Qwen3-ForcedAligner-0.6B")
    ap.add_argument("--lines-per-cue", type=int, default=1)
    ap.add_argument("--max-gap", type=float, default=2.0, help="don't join lines more than this many seconds apart")
    ap.add_argument("--min-duration", type=float, default=1.0, help="stretch short cues to this many seconds")
    ap.add_argument("--lead-in", type=float, default=0.1, help="show each cue this many seconds early")
    ap.add_argument("--drop-parens", action="store_true", help="leave out (backing vocal) text")
    ap.add_argument("--dump", help="also write the recognised words with times to this JSON file")
    args = ap.parse_args()

    lines = read_lyrics(args.lyrics, args.drop_parens)
    if not lines:
        sys.exit("No lyric lines found.")

    import torch
    from qwen_asr import Qwen3ASRModel

    dtype = torch.float32 if args.device == "cpu" else torch.bfloat16
    print(f"Loading {args.asr_model} + {args.aligner_model} on {args.device}...", flush=True)
    model = Qwen3ASRModel.from_pretrained(
        args.asr_model, dtype=dtype, device_map=args.device, max_new_tokens=1024,
        forced_aligner=args.aligner_model,
        forced_aligner_kwargs=dict(dtype=dtype, device_map=args.device),
    )

    print("Transcribing and timing the vocal stem...", flush=True)
    r = model.transcribe(audio=args.audio, language=args.language, return_time_stamps=True)[0]
    asr_words = [{"text": t.text, "start": float(t.start_time), "end": float(t.end_time)}
                 for t in (r.time_stamps or []) if norm(t.text or "")]
    if args.dump:
        with open(args.dump, "w", encoding="utf-8") as f:
            json.dump({"text": r.text, "words": asr_words}, f, ensure_ascii=False, indent=1)
    if not asr_words:
        sys.exit("The ASR heard no words in the audio.")

    spans, share = time_lines(lines, asr_words)
    spans = fill_gaps(lines, spans)
    cues = build_cues(lines, spans, max(1, args.lines_per_cue), args.max_gap)

    with open(args.output, "w", encoding="utf-8") as f:
        for n, c in enumerate(cues):
            start = max(0.0, c["start"] - args.lead_in)
            end = max(c["end"], start + args.min_duration)
            if n + 1 < len(cues):
                end = min(end, max(0.0, cues[n + 1]["start"] - args.lead_in) - 0.04)
            end = max(end, start + 0.3)
            f.write(f"{n + 1}\n{srt_time(start)} --> {srt_time(end)}\n" + "\n".join(c["lines"]) + "\n\n")

    interp = [lines[i][0] for i, s in enumerate(spans) if s is not None and len(s) > 2]
    dropped = [lines[i][0] for i, s in enumerate(spans) if s is None]
    print(f"Wrote {len(cues)} cues to {args.output} ({share:.0%} of lyric words matched to what was sung)")
    if interp:
        print(f"{len(interp)} line(s) timed by interpolation - check these:")
        for line in interp:
            print(f"  {line}")
    if dropped:
        print(f"{len(dropped)} line(s) left out (not heard):")
        for line in dropped:
            print(f"  {line}")


if __name__ == "__main__":
    main()
