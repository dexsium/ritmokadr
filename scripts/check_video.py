"""Verify an exported MP4 using ffprobe (FFmpeg)."""

import argparse
from fractions import Fraction
import json
import subprocess


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("file")
    parser.add_argument("--size", required=True, help="WIDTHxHEIGHT")
    parser.add_argument("--profile", required=True, choices=["h264", "sdr", "hlg", "pq"])
    parser.add_argument("--seconds", type=float)
    parser.add_argument("--fps", type=Fraction)
    parser.add_argument("--audio", action="store_true")
    args = parser.parse_args()
    result = subprocess.run(
        ["ffprobe", "-v", "error", "-show_streams", "-show_format", "-of", "json", args.file],
        capture_output=True, text=True, check=True,
    )
    info = json.loads(result.stdout)
    video = next((stream for stream in info["streams"] if stream["codec_type"] == "video"), {})
    audio = next((stream for stream in info["streams"] if stream["codec_type"] == "audio"), {})
    expected = {"codec_name": "h264" if args.profile == "h264" else "hevc"}
    expected["width"], expected["height"] = map(int, args.size.split("x"))
    if args.profile != "h264":
        expected.update(profile="Main 10", pix_fmt="yuv420p10le")
    if args.profile in ("sdr", "h264"):
        expected.update(color_primaries="bt709", color_transfer="bt709", color_space="bt709")
    else:
        transfer = "arib-std-b67" if args.profile == "hlg" else "smpte2084"
        expected.update(color_primaries="bt2020", color_transfer=transfer, color_space="bt2020nc")
    errors = [f"{key}: {video.get(key)!r}, expected {value!r}" for key, value in expected.items()
              if video.get(key) != value]
    if args.audio and audio.get("codec_name") != "aac":
        errors.append("Expected AAC audio")
    fps = Fraction(video.get("r_frame_rate", "0"))
    if args.fps and abs(fps - args.fps) > Fraction(1, 100):
        errors.append(f"Frame rate: {fps}, expected {args.fps}")
    if args.seconds is not None:
        duration = float(info["format"]["duration"])
        tolerance = 1 / float(fps or 24) + 0.025
        if abs(duration - args.seconds) > tolerance:
            errors.append(f"Duration: {duration:.3f}, expected {args.seconds:.3f}")
    if errors:
        raise SystemExit("\n".join(errors))
    print(json.dumps({key: video[key] for key in expected}, ensure_ascii=False))


if __name__ == "__main__":
    main()
