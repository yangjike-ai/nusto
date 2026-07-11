#!/bin/zsh
set -euo pipefail

repo_root="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$repo_root"

mode="${1:-gate0}"
case "$mode" in
  gate0|gate1|smoke) ;;
  *) echo "usage: $0 [gate0|gate1|smoke]" >&2; exit 64 ;;
esac

build_root="${NUSTO_PERF_BUILD_ROOT:-$repo_root/.build/perf}"
run_root="$(mktemp -d "${TMPDIR:-/tmp}/nusto-perf.XXXXXX")"
artifact_root="$build_root/evidence/$(date -u +%Y%m%dT%H%M%SZ)-$mode"
mkdir -p "$artifact_root"

app_pid=""
trace_pid=""
cleanup() {
  if [[ -n "$trace_pid" ]] && kill -0 "$trace_pid" 2>/dev/null; then kill "$trace_pid" 2>/dev/null || true; fi
  if [[ -n "$app_pid" ]] && kill -0 "$app_pid" 2>/dev/null; then kill "$app_pid" 2>/dev/null || true; fi
  rm -rf "$run_root"
}
trap cleanup EXIT INT TERM

if [[ "$mode" == "smoke" ]]; then
  settle_seconds="${NUSTO_PERF_SETTLE_SECONDS:-1}"
  warm_samples="${NUSTO_PERF_WARM_SAMPLES:-1}"
  switch_rounds="${NUSTO_PERF_SWITCH_ROUNDS:-1}"
  switches_per_round="${NUSTO_PERF_SWITCHES_PER_ROUND:-4}"
  trace_seconds="${NUSTO_PERF_TRACE_SECONDS:-3}"
else
  settle_seconds="${NUSTO_PERF_SETTLE_SECONDS:-60}"
  warm_samples="${NUSTO_PERF_WARM_SAMPLES:-3}"
  switch_rounds="${NUSTO_PERF_SWITCH_ROUNDS:-5}"
  switches_per_round="${NUSTO_PERF_SWITCHES_PER_ROUND:-100}"
  trace_seconds="${NUSTO_PERF_TRACE_SECONDS:-60}"
fi

for command in xcodebuild xcrun vmmap ps jq osascript swiftc; do
  command -v "$command" >/dev/null || { echo "missing required command: $command" >&2; exit 69; }
done

probe_source="$run_root/MarkerProbe.swift"
probe_binary="$run_root/marker-probe"
cat >"$probe_source" <<'SWIFT'
import AppKit
import CoreGraphics
import Foundation
import ScreenCaptureKit

@main
struct MarkerProbe {
    static func main() async {
        do {
            _ = NSApplication.shared
            let args = CommandLine.arguments
            guard args.count >= 2 else { throw ProbeError.usage }
            switch args[1] {
            case "preflight":
                guard CGPreflightScreenCaptureAccess() else { throw ProbeError.screenRecording }
                print("screen-recording=granted")
            case "now":
                print(DispatchTime.now().uptimeNanoseconds)
            case "find-window":
                guard args.count == 3 else { throw ProbeError.usage }
                let owner = args[2]
                let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
                let candidates = info.compactMap { entry -> (id: UInt32, area: Double)? in
                    guard entry[kCGWindowOwnerName as String] as? String == owner,
                          entry[kCGWindowLayer as String] as? Int == 0,
                          let id = entry[kCGWindowNumber as String] as? UInt32,
                          let bounds = entry[kCGWindowBounds as String] as? [String: Any],
                          let width = bounds["Width"] as? Double,
                          let height = bounds["Height"] as? Double else { return nil }
                    return (id, width * height)
                }
                guard let window = candidates.max(by: { $0.area < $1.area }) else { throw ProbeError.windowMissing }
                print(window.id)
            case "click-window-center":
                guard args.count == 3, let windowId = UInt32(args[2]) else { throw ProbeError.usage }
                let info = CGWindowListCopyWindowInfo(.optionIncludingWindow, windowId) as? [[String: Any]] ?? []
                guard let boundsDictionary = info.first?[kCGWindowBounds as String] as? [String: Any],
                      let bounds = CGRect(dictionaryRepresentation: boundsDictionary as CFDictionary) else { throw ProbeError.windowMissing }
                let point = CGPoint(x: bounds.midX, y: bounds.midY)
                CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
                CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
                CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
            case "type-text":
                guard args.count == 3 else { throw ProbeError.usage }
                var units = Array(args[2].utf16)
                guard let down = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true),
                      let up = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: false) else { throw ProbeError.eventCreation }
                down.keyboardSetUnicodeString(stringLength: units.count, unicodeString: &units)
                up.keyboardSetUnicodeString(stringLength: units.count, unicodeString: &units)
                down.post(tap: .cghidEventTap)
                up.post(tap: .cghidEventTap)
            case "press-key":
                guard args.count == 4, let keyCode = UInt16(args[2]) else { throw ProbeError.usage }
                let flags: CGEventFlags = args[3] == "control" ? .maskControl : []
                guard let down = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: true),
                      let up = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: false) else { throw ProbeError.eventCreation }
                down.flags = flags
                up.flags = flags
                down.post(tap: .cghidEventTap)
                up.post(tap: .cghidEventTap)
            case "wait-pixel":
                guard args.count == 9,
                      let windowId = UInt32(args[2]),
                      let red = UInt8(args[3]), let green = UInt8(args[4]), let blue = UInt8(args[5]),
                      let timeoutMS = Double(args[6]), let startNS = UInt64(args[7]),
                      let minimumPixels = Int(args[8]) else { throw ProbeError.usage }
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                guard let window = content.windows.first(where: { $0.windowID == windowId }) else { throw ProbeError.windowMissing }
                let filter = SCContentFilter(desktopIndependentWindow: window)
                let config = SCStreamConfiguration()
                config.width = max(1, Int(window.frame.width * 2))
                config.height = max(1, Int(window.frame.height * 2))
                config.showsCursor = false
                config.captureResolution = .best
                let deadline = DispatchTime.now().uptimeNanoseconds + UInt64(timeoutMS * 1_000_000)
                while DispatchTime.now().uptimeNanoseconds < deadline {
                    let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
                    if contains(image: image, red: red, green: green, blue: blue, minimumPixels: minimumPixels) {
                        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - startNS) / 1_000_000
                        print(String(format: "%.3f", elapsed))
                        return
                    }
                    try await Task.sleep(nanoseconds: 2_000_000)
                }
                throw ProbeError.markerTimeout
            default:
                throw ProbeError.usage
            }
        } catch {
            FileHandle.standardError.write(Data("marker-probe: \(error)\n".utf8))
            exit(1)
        }
    }

    static func contains(image: CGImage, red: UInt8, green: UInt8, blue: UInt8, minimumPixels: Int) -> Bool {
        let width = image.width
        let height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        guard let context = CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return false }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let tolerance = 22
        var matches = 0
        for offset in stride(from: 0, to: pixels.count, by: 4) {
            if abs(Int(pixels[offset]) - Int(red)) <= tolerance,
               abs(Int(pixels[offset + 1]) - Int(green)) <= tolerance,
               abs(Int(pixels[offset + 2]) - Int(blue)) <= tolerance {
                matches += 1
                if matches >= minimumPixels { return true }
            }
        }
        return false
    }

    enum ProbeError: Error, CustomStringConvertible {
        case eventCreation, markerTimeout, screenRecording, usage, windowMissing
        var description: String {
            switch self {
            case .eventCreation: "failed to create input event"
            case .markerTimeout: "target marker was not composited before timeout"
            case .screenRecording: "Screen Recording permission is required; no refresh-based fallback is allowed"
            case .usage: "invalid arguments"
            case .windowMissing: "Nusto main window is unavailable"
            }
        }
    }
}
SWIFT

swiftc -parse-as-library "$probe_source" -o "$probe_binary" -framework AppKit -framework CoreGraphics -framework ScreenCaptureKit
"$probe_binary" preflight

if ! osascript -e 'tell application "System Events" to get UI elements enabled' | grep -q true; then
  echo "Accessibility/Automation permission is required for System Events" >&2
  exit 77
fi

xcodebuild \
  -project nusto.xcodeproj \
  -scheme nusto \
  -configuration Profile \
  -derivedDataPath "$build_root" \
  CODE_SIGNING_ALLOWED=NO \
  'SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) PERFORMANCE_HARNESS' \
  build | tee "$artifact_root/profile-build.log"

app_binary="$build_root/Build/Products/Profile/Nusto.app/Contents/MacOS/Nusto"
test -x "$app_binary"

NUSTO_PERF_FIXTURE=warm-ten \
NUSTO_PERF_ROOT="$run_root/root" \
NUSTO_PERF_REMOTE=fake-five \
  "$app_binary" >"$artifact_root/nusto.log" 2>&1 &
app_pid=$!

for _ in {1..100}; do
  if ! kill -0 "$app_pid" 2>/dev/null; then
    echo "Nusto exited during launch; see $artifact_root/nusto.log" >&2
    exit 70
  fi
  window_id="$($probe_binary find-window Nusto 2>/dev/null || true)"
  [[ -n "$window_id" ]] && break
  sleep 0.1
done
[[ -n "${window_id:-}" ]] || { echo "Nusto main window did not appear" >&2; exit 70; }

osascript - "$app_binary" <<'APPLESCRIPT'
on run argv
  tell application "System Events"
    tell process "Nusto"
      set frontmost to true
    end tell
  end tell
end run
APPLESCRIPT

typeset -a marker_red=(240 40 40 240 170 20 245 160 90 245)
typeset -a marker_green=(40 220 120 160 60 210 80 220 90 210)
typeset -a marker_blue=(80 100 240 30 240 210 190 30 245 30)

select_target() {
  local workspace="$1" tab="$2"
  osascript - "$workspace" "$tab" <<'APPLESCRIPT'
on run argv
  set workspaceNumber to item 1 of argv
  set tabNumber to item 2 of argv
  tell application "System Events"
    tell process "Nusto"
      set frontmost to true
      keystroke workspaceNumber using {command down, option down}
      delay 0.01
      keystroke tabNumber using {command down}
    end tell
  end tell
end run
APPLESCRIPT
  "$probe_binary" click-window-center "$window_id"
}

type_terminal_command() {
  local command_text="$1"
  "$probe_binary" type-text "$command_text"
  "$probe_binary" press-key 36 none
}

send_usable_input_probe() {
  "$probe_binary" press-key 37 control
}

echo "Initializing ten terminal markers" | tee "$artifact_root/progress.log"
for workspace in {1..5}; do
  for tab in {1..2}; do
    index=$(( (workspace - 1) * 2 + tab ))
    select_target "$workspace" "$tab"
    sleep 0.35
    marker="NUSTO_FRAME_W${workspace}_T${tab}"
    command_text="printf '\\033[48;2;${marker_red[$index]};${marker_green[$index]};${marker_blue[$index]}m  ${marker}  \\033[0m\\n'"
    type_terminal_command "$command_text"
    sleep 0.15
    start_ns="$($probe_binary now)"
    "$probe_binary" wait-pixel "$window_id" "${marker_red[$index]}" "${marker_green[$index]}" "${marker_blue[$index]}" 5000 "$start_ns" 24 >/dev/null
  done
done

physical_mb() {
  perl -ne '
    sub mb { my ($n,$u)=@_; return $u eq "G" ? $n*1024 : $u eq "M" ? $n : $n/1024 }
    if (/^Physical footprint:\s+([0-9.]+)([KMG])/) { printf "%.3f", mb($1,$2); exit }
  ' "$1"
}

graphics_mb() {
  perl -ne '
    sub mb { my ($n,$u)=@_; return $u eq "G" ? $n*1024 : $u eq "M" ? $n : $n/1024 }
    if (/^(.*(?:IOSurface|IOKit|Metal|CoreAnimation|CG raster).*?)\s+([0-9.]+)([KMG])\s+([0-9.]+)([KMG])\s+/) { $sum += mb($4,$5) }
    END { printf "%.3f", $sum || 0 }
  ' "$1"
}

child_rss_mb() {
  local -a queue children all
  queue=("$app_pid")
  while (( ${#queue[@]} > 0 )); do
    local parent="${queue[1]}"
    queue=("${queue[@]:1}")
    children=("${(@f)$(pgrep -P "$parent" 2>/dev/null || true)}")
    for child in "${children[@]}"; do
      [[ -n "$child" ]] || continue
      all+=("$child")
      queue+=("$child")
    done
  done
  if (( ${#all[@]} == 0 )); then
    echo 0
  else
    ps -o rss= -p "${(j:,:)all}" | awk '{ sum += $1 } END { printf "%.3f\n", sum / 1024 }'
  fi
}

sample_memory() {
  local label="$1"
  local vmmap_file="$artifact_root/vmmap-$label.txt"
  vmmap -summary "$app_pid" >"$vmmap_file"
  local footprint graphics floor child
  footprint="$(physical_mb "$vmmap_file")"
  graphics="$(graphics_mb "$vmmap_file")"
  floor="$(awk -v total="$footprint" -v graphics="$graphics" 'BEGIN { value=total-graphics; if (value < 0) value=0; printf "%.3f", value }')"
  child="$(child_rss_mb)"
  print -r -- "$footprint|$graphics|$floor|$child|$vmmap_file"
}

warm_file="$run_root/warm.txt"
round_file="$run_root/round.txt"
graphics_file="$run_root/graphics.txt"
floor_file="$run_root/floor.txt"
child_file="$run_root/child.txt"
vmmap_file_list="$run_root/vmmap-files.txt"
frame_file="$run_root/frames.txt"
cpu_file="$run_root/cpu.txt"
usable_input_log="$run_root/root/usable-input-latency.jsonl"
: >"$warm_file"; : >"$round_file"; : >"$graphics_file"; : >"$floor_file"
: >"$child_file"; : >"$vmmap_file_list"; : >"$frame_file"; : >"$cpu_file"

for sample in $(seq 1 "$warm_samples"); do
  sleep "$settle_seconds"
  IFS='|' read -r footprint graphics floor child vmmap_path <<<"$(sample_memory "warm-$sample")"
  print -r -- "$footprint" >>"$warm_file"
  print -r -- "$graphics" >>"$graphics_file"
  print -r -- "$floor" >>"$floor_file"
  print -r -- "$child" >>"$child_file"
  print -r -- "$vmmap_path" >>"$vmmap_file_list"
done

trace_path="$artifact_root/nusto-time-profile.trace"
trace_toc="$artifact_root/nusto-time-profile-toc.xml"
rm -rf "$trace_path"
: >"$usable_input_log"
xcrun xctrace record --template 'Time Profiler' --attach "$app_pid" --output "$trace_path" >"$artifact_root/xctrace.log" 2>&1 &
trace_pid=$!
trace_started_at=$SECONDS
sleep 1
if ! kill -0 "$trace_pid" 2>/dev/null; then
  wait "$trace_pid" || true
  trace_pid=""
  echo "Instruments attach ended before switching; see $artifact_root/xctrace.log" >&2
  exit 77
fi

for round in $(seq 1 "$switch_rounds"); do
  for switch in $(seq 1 "$switches_per_round"); do
    workspace=$(( ((switch + round - 2) % 5) + 1 ))
    tab=$(( ((switch * 3 + round) % 2) + 1 ))
    index=$(( (workspace - 1) * 2 + tab ))
    start_ns="$($probe_binary now)"
    select_target "$workspace" "$tab"
    send_usable_input_probe
    "$probe_binary" wait-pixel "$window_id" "${marker_red[$index]}" "${marker_green[$index]}" "${marker_blue[$index]}" 5000 "$start_ns" 24 >>"$frame_file"
    ps -p "$app_pid" -o %cpu= | tr -d ' ' >>"$cpu_file"
  done
  sleep "$settle_seconds"
  IFS='|' read -r footprint graphics floor child vmmap_path <<<"$(sample_memory "round-$round")"
  print -r -- "$footprint" >>"$round_file"
  print -r -- "$child" >>"$child_file"
done

if ! kill -0 "$trace_pid" 2>/dev/null; then
  wait "$trace_pid" || true
  trace_pid=""
  echo "Instruments trace ended before the switching loop completed" >&2
  exit 77
fi
while (( SECONDS - trace_started_at < trace_seconds )); do
  ps -p "$app_pid" -o %cpu= | tr -d ' ' >>"$cpu_file"
  sleep 1
done
kill -INT "$trace_pid"
wait "$trace_pid" || true
trace_pid=""
xcrun xctrace export --input "$trace_path" --toc --output "$trace_toc" >>"$artifact_root/xctrace.log" 2>&1
test -s "$trace_toc" || { echo "Instruments trace TOC export was empty" >&2; exit 77; }

numbers_json() { jq -Rs 'split("\n") | map(select(length > 0) | tonumber)' "$1"; }
strings_json() { jq -Rs 'split("\n") | map(select(length > 0))' "$1"; }
p95="$(sort -n "$frame_file" | awk '{ values[NR]=$1 } END { if (NR == 0) exit 1; index=int((NR*0.95)+0.999999); print values[index] }')"
usable_input_summary="$(scripts/perf/summarize_usable_input_latency.sh "$usable_input_log")"
usable_input_artifact="$artifact_root/usable-input-latency.jsonl"
cp "$usable_input_log" "$usable_input_artifact"
expected_usable_input_count=$(( switch_rounds * switches_per_round ))
jq -e --argjson expected "$expected_usable_input_count" '.acceptedGenerationCount == $expected' \
  <<<"$usable_input_summary" >/dev/null || {
    echo "usable-input sample count did not match the switching workload" >&2
    exit 70
  }
remote_cpu="$(awk '$1 > 0 { sum += $1; count += 1 } END { if (count == 0) exit 1; printf "%.3f", sum/count }' "$cpu_file")"
hardware="$(system_profiler SPHardwareDataType | awk -F': ' '/Model Name|Model Identifier|Chip/ { gsub(/^ +/, "", $1); printf "%s%s: %s", separator, $1, $2; separator=", " } END { print "" }')"
os_version="$(sw_vers -productName) $(sw_vers -productVersion) ($(sw_vers -buildVersion))"
commit="$(git rev-parse HEAD)"
output="$artifact_root/gate-measurements.json"

jq -n \
  --arg mode "$mode" \
  --arg buildCommit "$commit" \
  --arg hardware "$hardware" \
  --arg os "$os_version" \
  --arg build "$commit Profile PERFORMANCE_HARNESS" \
  --arg trace "$trace_path" \
  --arg traceTOC "$trace_toc" \
  --arg usableInputLog "$usable_input_artifact" \
  --argjson warmTenRunsMB "$(numbers_json "$warm_file")" \
  --argjson switchingRoundRunsMB "$(numbers_json "$round_file")" \
  --argjson childProcessRunsMB "$(numbers_json "$child_file")" \
  --argjson graphicsOwnedMB "$(numbers_json "$graphics_file")" \
  --argjson nonGraphicsFloorMB "$(numbers_json "$floor_file")" \
  --argjson vmmapClassifiedRuns "$(strings_json "$vmmap_file_list")" \
  --argjson firstCorrectFrameMS "$(numbers_json "$frame_file")" \
  --argjson firstCorrectFrameP95MS "$p95" \
  --argjson usableInputMS "$(jq '.usableInputMS' <<<"$usable_input_summary")" \
  --argjson usableInputP95MS "$(jq '.usableInputP95MS' <<<"$usable_input_summary")" \
  --argjson acceptedGenerationCount "$(jq '.acceptedGenerationCount' <<<"$usable_input_summary")" \
  --argjson remoteOnCPUPercent "$remote_cpu" \
  '{
    schemaVersion: 1,
    mode: $mode,
    buildCommit: $buildCommit,
    hardware: $hardware,
    os: $os,
    build: $build,
    warmTenRunsMB: $warmTenRunsMB,
    switchingRoundRunsMB: $switchingRoundRunsMB,
    childProcessRunsMB: $childProcessRunsMB,
    remoteOnCPUPercent: $remoteOnCPUPercent,
    vmmapClassifiedRuns: $vmmapClassifiedRuns,
    graphicsOwnedMB: $graphicsOwnedMB,
    nonGraphicsFloorMB: $nonGraphicsFloorMB,
    graphicsClassification: "sum of vmmap resident rows matching IOSurface, IOKit, Metal, CoreAnimation, or CG raster",
    firstCorrectFrameMS: $firstCorrectFrameMS,
    firstCorrectFrameP95MS: $firstCorrectFrameP95MS,
    firstCorrectFrameProbe: "ScreenCaptureKit composited-window pixel marker; refresh dispatch is not observed",
    usableInputMS: $usableInputMS,
    usableInputP95MS: $usableInputP95MS,
    acceptedGenerationCount: $acceptedGenerationCount,
    usableInputProbe: "accepted TerminalSurface.sendKey generation latency recorded inside isolated NUSTO_PERF_ROOT",
    usableInputLog: $usableInputLog,
    timeProfilerTrace: $trace,
    timeProfilerTraceTOC: $traceTOC
  }' >"$output"

jq -e '
  (.warmTenRunsMB | length > 0 and all(.[]; . > 0)) and
  (.switchingRoundRunsMB | length > 0 and all(.[]; . > 0)) and
  (.childProcessRunsMB | length > 0 and all(.[]; . >= 0)) and
  (.remoteOnCPUPercent > 0) and
  (.firstCorrectFrameMS | length > 0 and all(.[]; . > 0)) and
  (.usableInputMS | length > 0 and all(.[]; . > 0)) and
  (.usableInputP95MS > 0) and
  (.acceptedGenerationCount == (.usableInputMS | length))
' "$output" >/dev/null

echo "$output"
