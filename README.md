# Live Wallpapers

Animated wallpapers for Mac. They are drawn live rather than played from a video, and they react a little when you move the cursor.

| | |
|---|---|
| ![Black Hole](Previews/black-hole.jpg) Black Hole | ![Northern Lights](Previews/northern-lights.jpg) Northern Lights |
| ![Jellyfish](Previews/jellyfish.jpg) Jellyfish | ![Rainy Window](Previews/rainy-window.jpg) Rainy Window |
| ![Beach From Above](Previews/beach-from-above.jpg) Beach From Above | ![Firefly Forest](Previews/firefly-forest.jpg) Firefly Forest |
| ![Storm Clouds](Previews/storm-clouds.jpg) Storm Clouds | ![Liquid Silk](Previews/liquid-silk.jpg) Liquid Silk |

There is also a Koi Pond.

## Download

1. Download `Live-Wallpapers.zip` from the [latest release](../../releases/latest) and unzip it.
2. Move **Live Wallpapers** to your Applications folder and open it.
3. macOS will block it the first time, because the app is not notarized by Apple. Open **System Settings > Privacy & Security**, scroll down, and click **Open Anyway**.
4. Pick a wallpaper from the new icon in the menu bar.

Needs macOS 13 or later. To start it with your Mac, add it in **System Settings > General > Login Items**.

To save memory and battery, choose **Off (Use Mac Wallpaper)** in the menu. Your normal wallpaper shows until you pick another one.

To use your own videos, choose **Open Wallpapers Folder** in the menu and put them there.

## Build it yourself

With Xcode installed:

```bash
Tools/build-app.sh
```

The app and the zip appear in `build/`.

## Add a scene

Make a folder in `Scenes` with two files:

- `Scene.metal`: the drawing code. `Scenes/Common.metal` is added in front of it, so its helpers are available.
- `scene.json`: the menu icon, images, frame rate and render width. Copy one from another scene to start.

Then preview and check it without touching your desktop:

```bash
swiftc -O LiveScene.swift Tools/RenderScene.swift -o build/render-scene
build/render-scene "Scenes/Black Hole" build --still 12
build/render-scene --check Scenes
```
