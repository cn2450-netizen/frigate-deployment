#!/bin/bash
for cam in camera_01 camera_02 camera_03 camera_04 camera_05 camera_06 camera_07 camera_09; do
  et=$(ps -eo etime,cmd | grep "${cam}_sub" | grep -v grep | awk '{print $1}')
  if [ -z "$et" ]; then
    echo -n "${cam}=MISSING "
  else
    echo -n "${cam}=${et} "
  fi
done
echo
