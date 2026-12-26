# Subtitle size in Last Light

A viewer can read one line comfortably, then switch from an embedded track to a translation supplied by the app and find the next line almost twice as large. **Give the viewer one size for all text tracks and show exactly what it means before they return to the film.**

[Player guidelines](guidelines.md) · [Interaction research](README.md) · [Flutter scene test](../../flutter_seekserve_ui/test/player_scene_test.dart)

<table>
  <tr>
    <td width="33%" align="center"><a href="../player/subtitle-size.png"><img src="../player/subtitle-size.png" width="238" alt="Portrait player with a live sentence, smaller and larger buttons, a size rail, 125% and Reset"></a></td>
    <td width="67%" align="center">
      <a href="../player/subtitle-landscape.png"><img src="../player/subtitle-landscape.png" width="510" alt="The same 125% sentence in landscape, above the subtitle size control"></a>
      <p><strong>One setting in both orientations</strong></p>
      <p>The <a href="../player/tracks.png">track sheet</a> opens a size editor. At 125% the sample requests 25 logical pixels in both views. The white mark shows the default.</p>
    </td>
  </tr>
</table>

These are Flutter captures of the production controls over a [fictional still](scene.md) with simulated playback events. The sample sentence is part of the editor.

## What the viewer does

1. Open **Audio and subtitles** or **Subtitles**. The subtitle section shows **Text size** and the current percentage. Keep that setting available when tracks exist but **Off** is selected.
2. Open the [size view](../../flutter_seekserve_ui/lib/src/player/ss_subtitle_size.dart) in the same sheet. A short localized sentence is visible even between lines of dialogue. Use the same type, size, weight, edge treatment and background as a real cue. Let it wrap at the available width.
3. Tap **A−** or **A+** for one step of five percentage points. Tap the rail to jump or drag across the **75% to 200%** range. The sentence and percentage update together. **Reset** returns to 100%.
4. Go back to the track list or tap **Done** to return to the film. Changes take effect immediately. The selected language, playback position and pause state stay where the viewer left them.

The supplied Prime Video screenshot shows five differently sized letter pairs and four appearance samples. It shows one interface on one device. The highlighted row combines questions about color, background and edges. A viewer who only wants larger dialogue should be able to answer one question at a time. A sentence exposes word spacing, ascenders, descenders and wrapping that a pair of letters cannot show.

## The discrepancy in SeekServe

At revision `5e3e46a`, [the video package](../../external/media_kit/media_kit_video/lib/src/subtitle/subtitle_view.dart) calculated the default text size as `32 × √min(1, width × height / 2,073,600)`. The inputs were the available layout dimensions. [The app-provided line](../../flutter_seekserve_ui/lib/src/player/ss_extra_subtitles.dart) used a fixed 24. The following values are calculations in logical pixels at normal text scale. They describe the requested type size. Glyph height depends on the typeface and script.

| Player bounds | Embedded or file text before | App text before | Last Light at 100% | Last Light at 150% |
| --- | ---: | ---: | ---: | ---: |
| 320 × 568 | 9.47 | 24 | 20 | 30 |
| 390 × 844 | 12.75 | 24 | 20 | 30 |
| 844 × 390 | 12.75 | 24 | 20 | 30 |
| 568 × 280 | 8.86 | 24 | 20 | 30 |

The [shared text policy](../../flutter_seekserve_ui/lib/src/player/ss_subtitle_text.dart) owns the reference size, range and step. It bases the size on the shorter display dimension. Use that reference for the sample even when the sheet is narrower than the picture. Apply the multiplier once, then apply the platform text scaler once. Rotation keeps the chosen percentage. A different source resolution on the same display must not resize dialogue.

The [overlay](../../flutter_seekserve_ui/lib/src/player/ss_player_overlay.dart) chooses one source at a time. While the host supplies a translation, the viewer should never see the corresponding source sentence behind it. The [player view](../../flutter_seekserve_ui/lib/src/player/ss_player_view.dart) disables the video package’s separate text layer. Direct users of the underlying video package and standalone subtitle line keep their own defaults.

### What the Flutter tests caught

The [player view tests](../../flutter_seekserve_ui/test/player_view_test.dart) measure text styles and layout bounds on controlled widget trees. They also count callbacks and check which state survives an edit.

| Case | Result |
| --- | --- |
| Switch from a player cue to an app translation at 390 × 844 | The old sizes were 12.75 and 24 logical pixels. Both now request 20. The source disappears and the host’s italic span survives. |
| Show the controls during two lines of dialogue | At 390 × 844 the caption’s lower edge moved from 820 to 736 dp. The timeline starts at 740 dp. Separate 640 × 360 and 568 × 280 checks keep both lines clear of Play and the timeline. |
| Drag across the size rail | In one run, 180 input movements produced 24 distinct value updates, zero video control rebuilds and zero track selections. The video state stayed mounted. |
| Change size through accessibility actions | With simulated 200% system text scaling, one increase took the requested type size from 40 to 42 logical pixels in both views. The test also checks the two ends of the mirrored rail and Reset. |

These counts isolate the work caused by the size editor. They provide no timing measurement for a decoder or display. See the [review instructions](guidelines.md#review-a-change) to reproduce the checks.

## What other players offer

This review uses product documentation and one supplied screenshot. It covers the named platforms. Features vary by release and device.

| Source | Documented behavior | Decision for Last Light |
| --- | --- | --- |
| [Netflix](https://help.netflix.com/en/node/100267) | Supported TVs offer size and style from paused playback. Android puts appearance in profile management, saves changes automatically and offers restore. | Keep direct access during playback, live changes and a clear way back to the default. |
| [Prime Video](https://www.primevideo.com/help?nodeId=GSCKYCF4RT6KFYXJ) | The playback menu selects the track. Only some devices offer size, color or presets there. | Keep size beside the language list. Identify the action with words and its current value. |
| [YouTube for Android](https://support.google.com/youtube/answer/100078?co=GENIE.Platform%3DAndroid&hl=en) and [Android captions](https://support.google.com/accessibility/android/answer/6006554?hl=en) | YouTube links to device settings. Android separates text size from caption style. | Make size independently adjustable. Avoid sending the viewer out of the film to change it. |
| [Apple on iPhone](https://support.apple.com/en-euro/guide/iphone/iph3e2e23d1/ios) | A custom caption style can combine font, size, opacity, edges and background. | Keep those properties stable during a size comparison. Changing an app accent must preserve dialogue contrast. |
| [VLC for Android 3.x](https://docs.videolan.me/vlc-user/android/3.X/en/more/settings/extra_subtitles.html) | The open-source player documents four sizes and separate color and weight choices. | Keep the two ends of the control obvious. Offer smaller steps between them. |
| [mpv](https://mpv.io/manual/stable/#options-sub-scale) | Window-relative and video-relative scaling differ. Overriding authored ASS styling can disturb positioned text. | Scope the control to text rendered by Flutter. Keep authored positioning outside this contract. |

## What viewers reported

These are self-selected public reports. Different devices, distances and versions can produce different answers. Repeated themes justify a test case. They do not measure prevalence or show that a reported issue still exists.

| Signal | Evidence and consequence |
| --- | --- |
| Neighboring choices can both be wrong | In a [Netflix discussion](https://www.reddit.com/r/netflix/comments/1bv6sih), one viewer found Medium familiar while another found it distracting. [Infuse viewers](https://community.firecore.com/t/more-granular-control-for-subtitle-font-size/18064) and a [Plex Android TV user](https://forums.plex.tv/t/android-tv-2026-24-1-srt-subtitles-now-too-big-on-normal-too-small-on-small-need-more-size-steps/947490) independently ask for finer adjustment. On a 20 dp reference, five percentage points change the requested size by one logical pixel. |
| A setting can be hard to find | An [Android viewer](https://www.reddit.com/r/AmazonPrimeVideo/comments/1nvna1u/change_subtitle_style_on_android/) struggled to locate Prime Video’s size setting. A [TV viewer](https://www.amazonforum.com/s/question/0D54P00007odtpCSAQ/caption-settings-how-and-where-can-i-make-them-larger) described a similar difficulty. Keep the entry visible alongside the subtitle choices and test it without prompting. |
| The sample can mislead | A [Just Player report](https://github.com/moneytoo/Player/issues/536) describes text smaller than the settings example. A [Jellyfin discussion](https://github.com/jellyfin/jellyfin-androidtv/issues/4314) contrasts stable reading size with precise placement of authored text. Compare the rendered type in the sample and real text paths at the same percentage. |
| Placement and format matter | One [Prime Video Android report](https://www.amazonforum.com/s/question/0D5at0000113viPCAQ/subtitles-appear-too-low-on-the-screen-in-the-android-app) describes low captions. [Infuse viewers](https://community.firecore.com/t/when-playing-some-movies-some-subtitles-options-disappear/43545) discuss format-dependent controls. Check the bottom inset and explain that text settings cannot change letters baked into video or images. |

## Constraints and review

[SsVideoPlayer](../../flutter_seekserve_ui/lib/src/player/ss_video_player.dart) keeps a size for the lifetime of its state. A host that needs the choice after the player is destroyed supplies `subtitleScale` and owns the notifier, its disposal and any durable storage. Do not promise account sync. [The video surface](../../external/media_kit/media_kit_video/lib/src/video/video_texture.dart) bypasses Flutter’s text view when native libass rendering is active. Picture subtitles and burned-in titles have no Flutter font to resize.

The upper bound is a product choice. [WCAG 1.4.4](https://www.w3.org/WAI/WCAG22/Understanding/resize-text.html) explicitly exempts captions. The sheet’s labels and actions still need to work at large system text sizes. Keep both tap controls available as [alternatives to dragging](https://www.w3.org/WAI/WCAG22/Understanding/dragging-movements.html).

For a viewer study, start with subtitles off and ask someone to make dialogue comfortable without naming the menu. Ask them to change language, rotate, restore the default and resume. Repeat with a screen reader and with the other hand. Record time to find the control, mistaken track changes, clipped words and differences between the preview and the first actual line. No viewer study has been run for this design.
