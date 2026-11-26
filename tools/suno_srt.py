"""Turn a Suno lyric alignment (the JSON from the Suno MCP's audio-lyrics-alignment) into an SRT.

Suno aligns the lyrics it generated, word by word, against the finished song. Its word
tokens carry the lyric line breaks ("!\\nHail" starts a new line at "Hail"; "\\n\\n" starts a
new stanza), so lines and stanzas come straight from the alignment. Lines wholly in
parentheses (directions such as "(chanted, unison)") are dropped; in-line parentheses stay.

Accepts the MCP response as saved ({"words": [{"word", "start_s", "end_s", ...}]}) or a
compact list of [word, start, end]. Standard library only:

    py -3.12 suno_srt.py alignment.json song.srt --lines-per-cue 2
"""
import argparse
import json
import re


def srt_time(t):
    ms = max(0, int(round(t * 1000)))
    h, ms = divmod(ms, 3600000)
    m, ms = divmod(ms, 60000)
    s, ms = divmod(ms, 1000)
    return f"{h:02}:{m:02}:{s:02},{ms:03}"


def load_words(path):
    data = json.load(open(path, encoding="utf-8-sig"))
    words = data["words"] if isinstance(data, dict) else data
    out = []
    for w in words:
        if isinstance(w, dict):
            out.append((w["word"], float(w["start_s"]), float(w["end_s"])))
        else:
            out.append((w[0], float(w[1]), float(w[2])))
    return out


def lines_from_words(words):
    """Returns [{"text", "start", "end", "stanza"}] in sung order."""
    lines, cur, stanza = [], None, 0

    def close():
        if cur and cur["text"].strip():
            cur["text"] = re.sub(r"\s+", " ", cur["text"]).strip()
            lines.append(cur)

    for tok, start, end in words:
        parts = tok.split("\n")
        # text before the first newline continues the current line
        if cur is not None:
            cur["text"] += parts[0]
            # punctuation riding on the next line's first word ("!\nHail") doesn't extend the line
            if re.search(r"\w", parts[0]):
                if not any(p.strip() for p in parts[1:]):
                    cur["end"] = end                      # " alive\n\n": the line's last word
                else:
                    cur["end"] = max(cur["end"], (start + end) / 2)  # "la\nI": shared with the next line's first word
        elif parts[0].strip():
            cur = {"text": parts[0], "start": start, "end": end, "stanza": stanza}
        for k, piece in enumerate(parts[1:], 1):
            close()
            if piece == "" and k < len(parts) - 1:
                stanza += 1          # "\n\n": blank line, new stanza
                cur = None
                continue
            cur = {"text": piece, "start": start, "end": end, "stanza": stanza} if piece.strip() else None
    close()
    # a direction line wholly in ( ) is not sung: drop it
    return [l for l in lines if not re.fullmatch(r"\(.*\)", l["text"])]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("alignment")
    ap.add_argument("output")
    ap.add_argument("--lines-per-cue", type=int, default=1)
    ap.add_argument("--max-gap", type=float, default=2.0, help="don't join lines more than this many seconds apart")
    ap.add_argument("--lead-in", type=float, default=0.1, help="show each cue this many seconds early")
    ap.add_argument("--min-duration", type=float, default=1.0)
    ap.add_argument("--offset", type=float, default=0.0, help="shift every cue, e.g. when the song starts later on the timeline")
    args = ap.parse_args()

    lines = lines_from_words(load_words(args.alignment))
    cues = []
    for l in lines:
        c = cues[-1] if cues else None
        if (c and len(c["lines"]) < args.lines_per_cue and c["stanza"] == l["stanza"]
                and l["start"] - c["end"] <= args.max_gap):
            c["lines"].append(l["text"]); c["end"] = l["end"]
        else:
            cues.append({"start": l["start"], "end": l["end"], "lines": [l["text"]], "stanza": l["stanza"]})

    with open(args.output, "w", encoding="utf-8") as f:
        for n, c in enumerate(cues):
            start = max(0.0, c["start"] - args.lead_in) + args.offset
            end = max(c["end"] + args.offset, start + args.min_duration)
            if n + 1 < len(cues):
                end = min(end, max(0.0, cues[n + 1]["start"] - args.lead_in) + args.offset - 0.04)
            end = max(end, start + 0.3)
            f.write(f"{n + 1}\n{srt_time(start)} --> {srt_time(end)}\n" + "\n".join(c["lines"]) + "\n\n")
    print(f"Wrote {len(cues)} cues ({len(lines)} lines) to {args.output}")


if __name__ == "__main__":
    main()
