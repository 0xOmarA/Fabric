"""Window-only recording and frame checks for the comparison sandbox."""
import json
import shutil
import subprocess
import time
from pathlib import Path

ROOT = Path('/Users/omarabdulla/personal/matrix/.build/slack-match')
WORK = ROOT / 'sandbox'
CAPTURES = ROOT / 'captures' / 'flicker'

SWIFT = r'''import AppKit
import AVFoundation
import CoreMedia
import CoreVideo
import ScreenCaptureKit
import Foundation

final class Capture: NSObject, SCStreamOutput, SCStreamDelegate {
    let writer: AVAssetWriter
    let input: AVAssetWriterInput
    let queue = DispatchQueue(label: "fabric.sandbox.capture")
    var times: [Double] = []
    var started = false
    init(url: URL, width: Int, height: Int) throws {
        writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 24000000,
                AVVideoExpectedSourceFrameRateKey: 120, AVVideoMaxKeyFrameIntervalKey: 60]])
        input.expectsMediaDataInRealTime = true
        super.init()
        guard writer.canAdd(input) else { throw NSError(domain:"capture",code:1) }
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? NSError(domain:"capture",code:2) }
    }
    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sample.isValid, CMSampleBufferDataIsReady(sample),
              CMSampleBufferGetImageBuffer(sample) != nil, writer.status == .writing else { return }
        let t = CMSampleBufferGetPresentationTimeStamp(sample)
        if !started { writer.startSession(atSourceTime: t); started = true }
        guard input.isReadyForMoreMediaData else { return }
        if input.append(sample) { times.append(CMTimeGetSeconds(t)) }
    }
}

@main struct Run {
 static func main() async {
  _ = NSApplication.shared
  do {
   let pid = pid_t(CommandLine.arguments[1]); let duration = Double(CommandLine.arguments[2])!
   let output = URL(fileURLWithPath: CommandLine.arguments[3])
   // Without the Screen Recording grant the capture would raise the system's prompt; the preflight never prompts.
   guard CGPreflightScreenCaptureAccess() else { fputs("capture refused: Screen Recording is not granted\n", stderr); exit(2) }
   let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
   guard let w = content.windows.filter({ $0.owningApplication?.processID == pid && $0.frame.width > 400 && $0.frame.height > 300 }).max(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }) else { throw NSError(domain:"no test window",code:3) }
   let config = SCStreamConfiguration()
   var filter = SCContentFilter(desktopIndependentWindow: w)
   if CommandLine.arguments.count > 4 && CommandLine.arguments[4] == "panels" {
    // The app's own panels and menus too, cut to the main window's rect on its display.
    let mid = CGPoint(x: w.frame.midX, y: w.frame.midY)
    guard let d = content.displays.first(where: { $0.frame.contains(mid) }) else { throw NSError(domain:"no display",code:4) }
    filter = SCContentFilter(display: d, including: content.windows.filter { $0.owningApplication?.processID == pid })
    config.sourceRect = CGRect(x: w.frame.minX - d.frame.minX, y: w.frame.minY - d.frame.minY, width: w.frame.width, height: w.frame.height)
   }
   config.width = Int(w.frame.width * 2); config.height = Int(w.frame.height * 2)
   config.minimumFrameInterval = CMTime(value: 1, timescale: 120)
   config.pixelFormat = kCVPixelFormatType_32BGRA; config.showsCursor = false
   config.queueDepth = 8; config.capturesAudio = false
   let cap = try Capture(url: output, width: config.width, height: config.height)
   let stream = SCStream(filter: filter, configuration: config, delegate: cap)
   try stream.addStreamOutput(cap, type: .screen, sampleHandlerQueue: cap.queue)
   try await stream.startCapture()
   print("READY"); fflush(stdout)
   try await Task.sleep(nanoseconds: UInt64(duration * 1_000_000_000))
   try await stream.stopCapture()
   await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
    cap.queue.async { cap.input.markAsFinished(); cap.writer.finishWriting { continuation.resume() } }
   }
   let report: [String: Any] = ["timestamps": cap.times, "window": w.windowID, "width": config.width, "height": config.height, "writerStatus": cap.writer.status.rawValue, "writerError": cap.writer.error?.localizedDescription ?? ""]
   let data = try JSONSerialization.data(withJSONObject: report, options: [.sortedKeys])
   print(String(decoding: data, as: UTF8.self))
  } catch { fputs("capture failed: \(error)\n", stderr); exit(1) }
 }
}
'''


def executable(panels=False):
    WORK.mkdir(parents=True, exist_ok=True)
    stem = 'window-recorder-panels' if panels else 'window-recorder'
    source, binary = WORK / (stem + '.swift'), WORK / stem
    if not binary.exists() or not source.exists() or source.read_text() != SWIFT:
        source.write_text(SWIFT)
        result = subprocess.run(['/usr/bin/xcrun', 'swiftc', '-parse-as-library', '-swift-version', '5', str(source), '-o', str(binary)], capture_output=True, text=True, timeout=180)
        if result.returncode:
            raise RuntimeError('recorder compilation failed: ' + result.stderr[-4000:])
    return binary


def record(name, seconds, pid, panels=False):
    import re
    if not re.fullmatch(r'[A-Za-z0-9_-]+', name) or not 0.2 <= seconds <= 60:
        raise ValueError('record takes a name and a duration between 0.2 and 60 seconds')
    if not shutil.which('ffmpeg'):
        raise RuntimeError('ffmpeg is required to extract frames')
    binary = executable(panels)
    folder = CAPTURES / name
    folder.mkdir(parents=True, exist_ok=False)
    # One capture at a time across every instance: concurrent ScreenCaptureKit streams stall each other.
    import fcntl
    lock = open(WORK / 'recorder.lock', 'w')
    deadline = time.time() + 300
    while True:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            break
        except BlockingIOError:
            if time.time() > deadline:
                raise RuntimeError('another recording held the recorder for five minutes')
            time.sleep(0.25)
    try:
        _capture(folder, seconds, pid, binary, panels)
    finally:
        lock.close()


def _capture(folder, seconds, pid, binary, panels=False):
    video = folder / 'window.mov'
    process = subprocess.Popen([str(binary), str(pid), str(seconds), str(video)] + (['panels'] if panels else []), stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, bufsize=1)
    import threading
    watchdog = threading.Timer(seconds + 45, process.kill)
    watchdog.start()
    try:
        line = process.stdout.readline().strip()
        if line != 'READY':
            out, err = process.communicate(timeout=30)
            raise RuntimeError('recording did not start: ' + line + out + err)
        print('Recording ' + str(folder), flush=True)
        out, err = process.communicate(timeout=seconds + 30)
    except subprocess.TimeoutExpired:
        process.kill()
        process.wait()
        raise RuntimeError('the recorder stalled and was stopped; record again')
    finally:
        watchdog.cancel()
    if process.returncode and process.returncode < 0:
        raise RuntimeError('the recorder stalled and was stopped; record again')
    if process.returncode:
        raise RuntimeError('recording failed: ' + err[-1000:])
    data = json.loads(out.strip().splitlines()[-1])
    times = data.get('timestamps', [])
    if data.get('writerStatus') != 2:
        (folder / 'timing.json').write_text(json.dumps(data, indent=2) + '\n')
        raise RuntimeError('video writer failed: ' + data.get('writerError', 'unknown error'))
    if len(times) < 2:
        raise RuntimeError('recording produced fewer than two frames')
    gaps = [b - a for a, b in zip(times, times[1:])]
    data.update(duration=seconds, effective_fps=(len(times) - 1) / (times[-1] - times[0]), frame_count=len(times),
                max_gap=max(gaps), gaps_over_1_60=sum(gap > 1 / 60 for gap in gaps))
    (folder / 'timing.json').write_text(json.dumps(data, indent=2) + '\n')
    result = subprocess.run(['ffmpeg', '-hide_banner', '-loglevel', 'error', '-i', str(video), '-fps_mode', 'passthrough', str(folder / 'frame-%06d.png')], capture_output=True, text=True, timeout=max(120, seconds * 10))
    if result.returncode:
        raise RuntimeError('frame extraction failed: ' + result.stderr[-1000:])
    print(json.dumps({'folder': str(folder), 'video': str(video), 'frames': len(times), 'effective_fps': data['effective_fps'],
                      'max_gap_seconds': data['max_gap'], 'gaps_over_1_60': data['gaps_over_1_60']}, indent=2))
    if data['effective_fps'] < 60:
        raise RuntimeError('capture averaged below 60 fps; the recording is not sufficient for the requested check')


def flicker(folder):
    try:
        import numpy as np
        from PIL import Image
    except ImportError:
        # A checkout may select a Python without the image packages while another installed Python has them.
        import sys
        candidates = sorted((Path.home() / '.pyenv' / 'versions').glob('*/bin/python3'), reverse=True)
        for candidate in candidates:
            if str(candidate) == sys.executable:
                continue
            check = subprocess.run([str(candidate), '-c', 'import numpy, PIL'], capture_output=True)
            if check.returncode == 0:
                code = 'import sys; sys.path.insert(0, sys.argv[1]); import slack_sandbox_record as r; r.flicker(sys.argv[2])'
                result = subprocess.run([str(candidate), '-c', code, str(Path(__file__).resolve().parent), str(folder)])
                if result.returncode:
                    raise RuntimeError('the frame checker failed')
                return
        raise RuntimeError('the frame checker requires a Python with numpy and Pillow')
    folder = Path(folder).resolve()
    files = sorted(folder.glob('frame-*.png'))
    if len(files) < 3:
        raise ValueError('need a frame folder containing at least three PNG frames')
    frames = []
    video = folder / 'window.mov'
    if video.exists() and shutil.which('ffmpeg'):
        proc = subprocess.Popen(['ffmpeg', '-hide_banner', '-loglevel', 'error', '-i', str(video), '-fps_mode', 'passthrough',
                                 '-vf', 'scale=280:196,format=gray', '-f', 'rawvideo', 'pipe:1'],
                                stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        stride = 280 * 196
        while True:
            raw = proc.stdout.read(stride)
            if not raw:
                break
            if len(raw) != stride:
                raise RuntimeError('truncated decoded frame')
            frames.append(np.frombuffer(raw, dtype=np.uint8).reshape((196, 280)).astype(np.int16))
        err = proc.stderr.read().decode(errors='replace')
        if proc.wait() or len(frames) != len(files):
            raise RuntimeError(f'video yielded {len(frames)} frames but folder holds {len(files)}: {err}')
    else:
        for path in files:
            with Image.open(path) as im:
                frames.append(np.asarray(im.convert('L').resize((280, 196)), dtype=np.int16))
    findings = []
    for i, middle in enumerate(frames):
        if float(middle.std()) < 3:
            findings.append({'frame': i + 1, 'kind': 'blank or nearly uniform', 'stddev': round(float(middle.std()), 2)})
        if i == 0 or i + 1 >= len(frames):
            continue
        before = frames[i - 1]
        after_one = frames[i + 1]
        if middle.std() < before.std() * .45 and after_one.std() > before.std() * .8:
            findings.append({'frame': i + 1, 'kind': 'possible blank or unstyled frame'})
        for length in range(1, min(4, len(frames) - i - 1) + 1):
            after = frames[i + length]
            changed = np.abs(middle - before) > 16
            restored = np.abs(after - before) < 6
            ratio = float((changed & restored).mean())
            if ratio > .001:
                findings.append({'frame': i + 1, 'end_frame': i + length, 'kind': 'transient region candidate', 'restored_fraction': round(ratio, 4)})
                break
        # A broad difference can be a layout jump, a transition or new content; preserve it for review.
        broad = float((np.abs(middle - before) > 35).mean())
        if broad > .15:
            findings.append({'frame': i + 1, 'kind': 'large visual change or layout jump candidate', 'changed_fraction': round(broad, 4)})
    timing_path = folder / 'timing.json'
    timing = json.loads(timing_path.read_text()) if timing_path.exists() else {}
    timestamps = timing.get('timestamps', [])
    gaps = [b - a for a, b in zip(timestamps, timestamps[1:])]
    report = {'frames': len(files), 'effective_fps': timing.get('effective_fps'),
              'max_gap_seconds': max(gaps) if gaps else None,
              'gaps_over_1_60': sum(gap > 1 / 60 for gap in gaps), 'findings': findings,
              'limitations': 'Candidates need visual review. Small color-only changes, unstyled frames and missed capture intervals may escape detection.'}
    path = folder / 'flicker-report.json'
    path.write_text(json.dumps(report, indent=2) + '\n')
    print(json.dumps({'report': str(path), 'findings': len(findings), 'frames': len(files), 'effective_fps': timing.get('effective_fps')}, indent=2))
