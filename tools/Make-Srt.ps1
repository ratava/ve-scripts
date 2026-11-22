<#
.SYNOPSIS
    Makes an SRT from a vocal stem and its lyrics: Qwen3-ASR hears where each word
    is sung, and the subtitle text comes from your lyrics file.

.DESCRIPTION
    EXPERIMENTAL - NOT RELIABLE ON SINGING. Tested on a 4-minute sung track (2026-11-22):
    the words were recognised well, but Qwen3-ForcedAligner collapsed sung lines onto a
    few timestamps (1 of 28 cues within 0.3 s of a hand-timed SRT). For a Suno song use
    the Suno MCP's lyric alignment with suno_srt.py instead.

    Qwen3-ASR-1.7B transcribes the vocal stem with word timestamps (from
    Qwen3-ForcedAligner-0.6B). The recognised words are matched to the lyrics,
    so misheard words never reach the subtitles. Lines the ASR missed are timed
    by interpolation and listed at the end so you can check them.

    Suno lyrics can be used as they are: tags in [ ] or { } are removed, on
    their own line or inside one. Text in ( ) is kept (Suno sings it as backing
    vocals) unless -DropParens; a whole line in ( ) that isn't heard, such as
    "(chanted, unison)", is left out. Blank lines and tags mark stanzas, and
    -LinesPerCue never joins lines across a stanza.

    Needs the qwen-asr Python environment (default C:\venvs\qwen-asr):
        py -3.12 -m venv C:\venvs\qwen-asr
        C:\venvs\qwen-asr\Scripts\python.exe -m pip install -U qwen-asr
    The models (about 5 GB) download on first use.

.EXAMPLE
    .\Make-Srt.ps1 -AudioFile "song_(Vocals)_UVR-MDX-NET-Inst_HQ_3.wav" -LyricsFile lyrics.txt

.EXAMPLE
    .\Make-Srt.ps1 -AudioFile vocals.wav -LyricsFile lyrics.txt -LinesPerCue 2     # couplets

.EXAMPLE
    .\Make-Srt.ps1 -AudioFile vocals.wav -LyricsFile paroles.txt -Language French -OutputFile paroles.srt
.NOTES
    DISCLAIMER: Provided as-is, without warranty of any kind. Use at your own
    risk. Test on copies of your files first; the author accepts no
    responsibility for lost or damaged files or any other problems caused by
    running this script.
#>
param(
    [Parameter(Mandatory = $true)] [string] $AudioFile,
    [Parameter(Mandatory = $true)] [string] $LyricsFile,
    # Default: the lyrics file's name with .srt, next to it.
    [string] $OutputFile,
    [ValidateSet('English', 'French', 'German', 'Spanish', 'Italian', 'Portuguese', 'Russian',
        'Japanese', 'Korean', 'Chinese', 'Cantonese')] [string] $Language = 'English',
    # Lyric lines per subtitle (2 = couplets). Lines are never joined across stanzas.
    [ValidateRange(1, 4)] [int] $LinesPerCue = 1,
    # Don't join lines sung more than this many seconds apart.
    [double] $MaxGap = 2.0,
    # Short cues are stretched to at least this many seconds (never past the next cue).
    [double] $MinDuration = 1.0,
    # Each cue appears this many seconds before its first word.
    [double] $LeadIn = 0.1,
    # Leave out text in ( ), which Suno uses for backing vocals.
    [switch] $DropParens,
    # Qwen3-ASR size: 1.7B is more accurate, 0.6B is faster.
    [ValidateSet('1.7B', '0.6B')] [string] $AsrSize = '1.7B',
    # cpu, or xpu for the Intel GPU (needs the XPU build of PyTorch in the venv).
    [ValidateSet('cpu', 'xpu')] [string] $Device = 'cpu',
    # Also save the recognised words with their times (JSON), for checking.
    [string] $DumpWords,
    [string] $VenvPath = 'C:\venvs\qwen-asr'
)

$py = Join-Path $VenvPath 'Scripts\python.exe'
if (-not (Test-Path $py)) {
    "Python environment not found at $VenvPath. Set it up with:"
    "  py -3.12 -m venv $VenvPath"
    "  $py -m pip install -U qwen-asr"
    return
}
foreach ($f in $AudioFile, $LyricsFile) {
    if (-not (Test-Path -LiteralPath $f)) { "File not found: $f"; return }
}
$AudioFile = (Resolve-Path -LiteralPath $AudioFile).Path
$LyricsFile = (Resolve-Path -LiteralPath $LyricsFile).Path
if (-not $OutputFile) { $OutputFile = [IO.Path]::ChangeExtension($LyricsFile, '.srt') }

$env:HF_HUB_DISABLE_SYMLINKS_WARNING = '1'
$inv = [Globalization.CultureInfo]::InvariantCulture
$pyArgs = @((Join-Path $PSScriptRoot 'align_lyrics.py'), $AudioFile, $LyricsFile, $OutputFile,
    '--language', $Language, '--device', $Device, '--asr-model', "Qwen/Qwen3-ASR-$AsrSize",
    '--lines-per-cue', "$LinesPerCue", '--max-gap', $MaxGap.ToString($inv),
    '--min-duration', $MinDuration.ToString($inv), '--lead-in', $LeadIn.ToString($inv))
if ($DropParens) { $pyArgs += '--drop-parens' }
if ($DumpWords) { $pyArgs += @('--dump', $DumpWords) }
& $py @pyArgs
if ($LASTEXITCODE -ne 0) { "Alignment failed (exit code $LASTEXITCODE)." }
