<#
.SYNOPSIS
    Makes audio-separator run its ONNX models through OpenVINO (NPU, GPU or CPU).
    Runs in a normal (non-admin) PowerShell. Run again after upgrading audio-separator.

.DESCRIPTION
    1. Pins OpenVINO to 2025.4.1. onnxruntime-openvino 1.24.x is built against it;
       with 2026.x the provider fails to load and onnxruntime silently falls back
       to the plain CPU.
    2. Patches audio-separator's CPU fallback to use the OpenVINO execution
       provider. Device, cache folder and an optional static input shape (the NPU
       needs one) come from environment variables that Split-Stems.ps1 sets.
    The original separator.py is kept as separator.py.bak.

    Set up the environment first:
        py -3.12 -m venv C:\venvs\ov-env
        C:\venvs\ov-env\Scripts\python.exe -m pip install "audio-separator[cpu]"
        C:\venvs\ov-env\Scripts\python.exe -m pip uninstall -y onnxruntime
        C:\venvs\ov-env\Scripts\python.exe -m pip install onnxruntime-openvino==1.24.1
.NOTES
    DISCLAIMER: Provided as-is, without warranty of any kind. Use at your own
    risk. The author accepts no responsibility for any problems caused by
    running this script.
#>
param(
    [string] $VenvPath = 'C:\venvs\ov-env'
)

$py = Join-Path $VenvPath 'Scripts\python.exe'
$f = Join-Path $VenvPath 'Lib\site-packages\audio_separator\separator\separator.py'
if (-not (Test-Path $f)) { "audio-separator not found in $VenvPath"; return }

& $py -m pip install -q "openvino==2025.4.1"

$old = 'self.onnx_execution_provider = ["CPUExecutionProvider"]'
$new = 'self.onnx_execution_provider = ([("OpenVINOExecutionProvider", {k: v for k, v in {"device_type": os.environ.get("ORT_OPENVINO_DEVICE", "NPU"), "cache_dir": os.environ.get("ORT_OPENVINO_CACHE", "C:/temp/ov-cache"), "reshape_input": os.environ.get("ORT_OPENVINO_RESHAPE", "")}.items() if v})] if "OpenVINOExecutionProvider" in ort.get_available_providers() else ["CPUExecutionProvider"])'

# Always patch from the original, so running this again is safe. An unpatched separator.py
# (first run, or audio-separator was upgraded) becomes the new original.
$current = [IO.File]::ReadAllText($f)
if ($current.Contains('OpenVINOExecutionProvider') -and (Test-Path "$f.bak")) {
    $src = [IO.File]::ReadAllText("$f.bak")
} else {
    $src = $current
    Copy-Item $f "$f.bak" -Force
}
if (-not $src.Contains($old)) { "Pattern not found in separator.py - audio-separator has changed; patch not applied."; return }
[IO.File]::WriteAllText($f, $src.Replace($old, $new))
"Patched $f (original kept as separator.py.bak); OpenVINO pinned to 2025.4.1"
