# GrabVid
iOS browser that detects videos on any page, downloads them, and plays them with a gesture-driven player.

## Build the IPA (no Mac needed)
1. Create a GitHub repo, upload everything in this folder (including `.github`), push to `main`.
2. Open the Actions tab; the "Build IPA" workflow runs (or run it manually).
3. When done, the unsigned `GrabVid.ipa` is under Releases > "Latest build" (and as a workflow artifact).
4. In SideStore, add the Release's IPA download link (or download the IPA and open it in SideStore).

Free Apple ID: re-sign every 7 days (SideStore refreshes automatically).

## Features
- Browser: tabs, bookmarks, history, ad/popup blocking, Share menu with "Download Video" (plus tap-on-video detection).
- Downloads: background, pause/resume, Wi-Fi only. HLS streams that use fragmented MP4 become a normal .mp4;
  other HLS streams are saved as offline packages that play inside GrabVid only.
- Library: folders, rename, move, thumbnails, share.
- Player: hold = fast play, double tap = skip, horizontal swipe = jog scrub, Share/Download button, compact Liquid Glass volume & mute control,
  timeline frame preview, subtitles (.srt/.vtt + embedded), audio tracks, Picture in Picture, AirPlay,
  lock screen controls, background audio, next/previous video, auto-hide controls, resume position.
- Play any direct video URL from Library > link icon.
- Optional Face ID lock.

## Not supported
blob: videos, DRM content, encrypted HLS export to MP4.
