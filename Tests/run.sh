#!/bin/zsh
set -eu
cd "${0:A:h}/.."
root="$PWD"
./build.sh test
mkdir -p ../../work/native/fixtures
cd ../../work/native
"$root/Tests/hdr.sh"
(
  export LUMA_CAST_VIDEO="$PWD/smpte2084.mkv"
  export LUMA_CAST_TEST_APP="$PWD/TestCinema.app/Contents/MacOS/Luma"
  cd "$root/Cast"
  go test -mod=vendor -count=1 -v ./...
)
ffmpeg -y -v error -stream_loop 5 -i "$root/Resources/Scene0.mp4" -i "$root/Tests/sample.srt" -f lavfi -i 'anullsrc=r=48000:cl=stereo' -i "$root/Tests/chapters.txt" -map 0:v -map 1:s -map 2:a -map_chapters 3 -c:v copy -c:s srt -disposition:s:0 default -c:a aac -t 60 'fixtures/暮色山海.S01E01.1080p.mkv'
cp "$root/Resources/Scene1.mp4" 'fixtures/暮色山海.S01E02.mp4'
cp "$root/Resources/Scene2.mp4" 'fixtures/绯色回声.720p.mp4'
./TestCinema.app/Contents/MacOS/Luma "$@" > results.log
cat results.log
if grep -q "^FAIL " results.log; then exit 1; fi
if [[ "${1:-}" == "--check-display-idle" ]]; then
  grep -q "^PASS pause releases display after long playback" results.log
elif [[ "${1:-}" == "--check-visible" ]]; then
  grep -q "^PASS visible 4K playback" results.log
else
  grep -q "^PASS stop during playback releases display" results.log
fi
