# ISORecorder

ISORecorder is a Mac app that saves each camera, microphone, and [NDI®](https://ndi.video/) feed to its own recording. Use it when you want separate files to edit after a shoot or live production.

## Get ISORecorder

Download [ISORecorder from GitHub Releases](https://github.com/davbeck/ISORecorder/releases/latest), unzip it, and move `ISORecorder.app` to Applications. It runs on macOS 15.1 or later and includes the NDI runtime.

To build from source, follow the [contributor guide](CONTRIBUTING.md) for Xcode, the NDI SDK, and signing setup.

## Make a recording

1. In **Settings → Sources**, click **+** and add the cameras, microphones, or network feeds you want to record.
2. In **Settings → Record**, choose where to save the files. The default is **Movies → Recordings**.
3. Click **Start Recording** in the main window. Watch the previews, audio meters, and source status to check that each input is working.
4. Click **Chop** to start a new section while recording, or **Stop Recording** when you’re done. Open the recording folder from the main window to find the files.

## Use ISORemote

ISORemote is a companion app for macOS 26, iOS 26, and iPadOS 26 or later. It lets you check source previews and audio levels and start, chop, or stop a recording from another device on the same local network. Run the **ISORemote** scheme and select your recorder in the app. If the recorder doesn’t appear, check local network permissions and confirm that **Remote control server enabled** is on in ISORecorder’s **Settings → Feature Flags**.

## Connect ProPresenter

Enable the network API in ProPresenter. In ISORecorder, open **Settings → ProPresenter**, enable the connection, and enter the host and port. You can have ISORecorder start and stop with ProPresenter capture, or start a new recording section when the playlist item changes.

## License

ISORecorder is available under the [MIT License](LICENSE). The NDI SDK has its own [license terms](https://docs.ndi.video/all/developing-with-ndi/sdk/licensing).

NDI® is a registered trademark of Vizrt NDI AB.
