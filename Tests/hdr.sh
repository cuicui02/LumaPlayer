#!/bin/zsh
set -eu
for mode in smpte2084 arib-std-b67; do
  trc=16
  size=3840x2160
  if [[ "$mode" == arib-std-b67 ]]; then trc=18; size=1280x720; fi
  ffmpeg -y -v error -f lavfi -i "testsrc2=size=${size}:rate=24:duration=10" -an -vf "format=yuv420p10le,setparams=color_primaries=bt2020:color_trc=${trc}:colorspace=bt2020nc" -c:v libx265 -preset ultrafast -threads 3 -x265-params "log-level=error:pools=5:colorprim=9:transfer=${trc}:colormatrix=9:keyint=24" -color_primaries bt2020 -color_trc "$trc" -colorspace bt2020nc "$mode.mkv"
  [[ "$(ffprobe -v error -select_streams v:0 -of csv=p=0 -show_entries stream=color_transfer "$mode.mkv")" == "$mode" ]]
done
