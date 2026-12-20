# Install Hop

Hop needs macOS 26 or newer. The ready-made build is for Apple silicon Macs.

## From the zip

1. Unzip it.
2. In Terminal, run the script inside the folder:

   ```sh
   sh ~/Downloads/Hop-*/install.sh
   ```

The script quits a running Hop, copies `Hop.app` to `~/Applications` and opens it. Run the same script again to update to a newer zip. Your settings, clipboard history and shelf stay.

On first launch Hop walks through setup. It asks for Accessibility (for the hotkeys and Write with AI) and for notifications (for the Metal Manager warning when an app hogs the Mac). Press `⌥ Space` to open Hop and `⌥ V` for clipboard history.

For video and photo downloads, also run `brew install yt-dlp gallery-dl ffmpeg`.

This build is not notarized by Apple. The script removes the download flag from its own copy, so macOS opens it. If you copy `Hop.app` by hand and macOS refuses to open it, run:

```sh
xattr -dr com.apple.quarantine ~/Applications/Hop.app
```

## From source

You need the Xcode command line tools (`xcode-select --install`).

```sh
git clone https://github.com/kratos-respawned/hop.git
cd hop
./build.sh install
```

`./build.sh package` makes the zip described above in `build/`.

## Remove

```sh
pkill -x Hop; rm -rf ~/Applications/Hop.app
```

Hop's data stays in `~/Library/Application Support/Hop`. Delete that folder to remove it.
