<#
.SYNOPSIS
    Splits an audio file into Vocals and Instrumental stems with audio-separator
    (UVR MDX-Net), running the model on the NPU, GPU or CPU through OpenVINO.

.DESCRIPTION
    Needs the ov-env Python environment with audio-separator and
    onnxruntime-openvino, and audio-separator patched to use the OpenVINO
    execution provider, with OpenVINO pinned to 2025.4.1 to match
    onnxruntime-openvino 1.24 (Enable-OpenVinoSeparator.ps1 does both). Without them it
    silently runs on the plain CPU provider whatever -Accelerator says.

    Measured on a Core Ultra 7 (Lunar Lake), per 6 s chunk of UVR-MDX-NET-Inst_HQ_3:
    plain CPU 2.4 s, GPU 0.16 s, NPU 0.12 s (NPU compiles for ~20 s the first time).

    The stems are written next to the input file unless -OutputDir is given:
      <name>_(Vocals)_<model>.wav
      <name>_(Instrumental)_<model>.wav

    The first run on a device compiles the model (slow); later runs load it
    from the OpenVINO cache.

.EXAMPLE
    .\Split-Stems.ps1 -InputFile recording.wav

.EXAMPLE
    .\Split-Stems.ps1 -InputFile song.mp3 -Accelerator GPU -OutputFormat FLAC

.EXAMPLE
    .\Split-Stems.ps1 -InputFile song.wav -Accelerator CPU -OutputDir C:\temp\stems
.NOTES
    DISCLAIMER: Provided as-is, without warranty of any kind. Use at your own
    risk. Test on copies of your files first; the author accepts no
    responsibility for lost or damaged files or any other problems caused by
    running this script.
#>
param(
    [Parameter(Mandatory = $true)] [string] $InputFile,
    # Where the model runs. NPU and GPU use OpenVINO; CPU uses OpenVINO's CPU device.
    [ValidateSet('NPU', 'GPU', 'CPU')] [string] $Accelerator = 'NPU',
    [string] $Model = 'UVR-MDX-NET-Inst_HQ_3.onnx',
    # Folder for the stems. Default: the input file's folder.
    [string] $OutputDir,
    [ValidateSet('WAV', 'FLAC', 'MP3')] [string] $OutputFormat = 'WAV',
    # Python environment that has audio-separator and onnxruntime-openvino.
    [string] $VenvPath = 'C:\venvs\ov-env',
    # Compiled-model cache, so later runs skip the slow compile.
    [string] $CacheDir = 'C:\temp\ov-cache',
    # Where audio-separator keeps its models (its default /tmp/audio-separator-models is C:\tmp\... on Windows).
    [string] $ModelDir = 'C:\tmp\audio-separator-models'
)

$exe = Join-Path $VenvPath 'Scripts\audio-separator.exe'
if (-not (Test-Path $exe)) {
    "audio-separator not found at $exe. Pass -VenvPath with the folder of your Python environment."
    return
}
if (-not (Test-Path -LiteralPath $InputFile)) {
    "Input file not found: $InputFile"
    return
}
$InputFile = (Resolve-Path -LiteralPath $InputFile).Path
if (-not $OutputDir) { $OutputDir = Split-Path $InputFile -Parent }
New-Item -ItemType Directory -Force $OutputDir | Out-Null
New-Item -ItemType Directory -Force $CacheDir | Out-Null

# Warn if audio-separator hasn't been patched for OpenVINO
$sepPy = Join-Path $VenvPath 'Lib\site-packages\audio_separator\separator\separator.py'
if ((Test-Path $sepPy) -and -not (Select-String -Path $sepPy -Pattern 'OpenVINOExecutionProvider' -Quiet)) {
    "Warning: audio-separator isn't patched for OpenVINO, so this will run on the plain CPU."
    "Run Enable-OpenVinoSeparator.ps1 (in this folder) once, and again after upgrading audio-separator."
}

$saved = @{}
foreach ($n in 'ORT_OPENVINO_DEVICE', 'ORT_OPENVINO_CACHE', 'ORT_OPENVINO_RESHAPE', 'Path') {
    $saved[$n] = [Environment]::GetEnvironmentVariable($n, 'Process')
}

# onnxruntime only loads the OpenVINO provider if OpenVINO's DLLs are on PATH
$ovLibs = Join-Path $VenvPath 'Lib\site-packages\openvino\libs'
if (Test-Path $ovLibs) { $env:Path = "$ovLibs;$env:Path" }
else { "Warning: OpenVINO libraries not found in $VenvPath; the split will fall back to the plain CPU." }

$env:ORT_OPENVINO_DEVICE = $Accelerator
$env:ORT_OPENVINO_CACHE = $CacheDir
$env:ORT_OPENVINO_RESHAPE = ''

# The NPU needs fixed input shapes; the MDX models have a dynamic batch axis, so pin it to 1
# (audio-separator runs MDX with batch size 1 by default).
$modelPath = Join-Path $ModelDir $Model
if ($Accelerator -eq 'NPU' -and (Test-Path $modelPath)) {
    $pyExe = Join-Path $VenvPath 'Scripts\python.exe'
    # No double quotes in the Python: PowerShell 5.1 strips them from native-command arguments
    $shapeCode = 'import sys, onnxruntime as o; i = o.InferenceSession(sys.argv[1], providers=[''CPUExecutionProvider'']).get_inputs()[0]; print(i.name + ''['' + '',''.join(str(d) if isinstance(d, int) else ''1'' for d in i.shape) + '']'')'
    $env:ORT_OPENVINO_RESHAPE = (& $pyExe -I -c $shapeCode $modelPath 2>$null | Select-Object -Last 1)
    if ($env:ORT_OPENVINO_RESHAPE) { "NPU shape:  $env:ORT_OPENVINO_RESHAPE" }
} elseif ($Accelerator -eq 'NPU') {
    "Model not downloaded yet, so the NPU shape can't be pinned. If the NPU stalls, run once with -Accelerator GPU to download it."
}

"Splitting:  $InputFile"
"Model:      $Model on $Accelerator (OpenVINO)"
"Stems to:   $OutputDir"

$start = Get-Date
try {
    & $exe $InputFile -m $Model --model_file_dir $ModelDir --output_dir $OutputDir --output_format $OutputFormat
    $code = $LASTEXITCODE
} finally {
    foreach ($n in $saved.Keys) { [Environment]::SetEnvironmentVariable($n, $saved[$n], 'Process') }
}

if ($code -ne 0) {
    "audio-separator failed (exit code $code)."
    if ($Accelerator -eq 'NPU') { "If the NPU couldn't compile the model, try -Accelerator GPU." }
    return
}
"Done in {0:mm\:ss}." -f ((Get-Date) - $start)
