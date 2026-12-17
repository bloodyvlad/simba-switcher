<img align="right" src="macos/Resources/SimbaPressed.png" width="144" alt="Simba pressing a key with his paw">

# Simba Switcher

**Automatic keyboard layout switching for macOS. Free forever.**

Typed `ghbdtn` when you meant `привет`? Press **Space**. In Automatic mode, Simba fixes the word, keeps the space, and switches your keyboard to Russian so you can keep typing. Watch the menu bar and you’ll see Simba switch layouts for you with his paw. 🐾

**[Download Simba Switcher 0.8.4](https://github.com/bloodyvlad/simba-switcher/releases/download/v0.8.4/Simba-Switcher-0.8.4-macos-arm64.dmg)** · Apple silicon · macOS 13 or later · [All releases](https://github.com/bloodyvlad/simba-switcher/releases)

## How Simba helps

- **Switch automatically between up to five languages.** Choose two to five keyboard layouts. When you press Space, Simba checks which language fits the word you just typed.
- **Fix a whole sentence.** Select the text and tap **Right Option** to cycle through your layouts. With nothing selected, the same shortcut fixes the last word or undoes a recent automatic correction.
- **Choose where Simba works.** Use automatic switching in chat, keep your code editor on manual, or set a preferred layout for an app when it opens.
- **Keep names and technical terms as you type them.** Add words to Exclusions or create your own replacements in **Settings → Words**.
- **Work offline.** The [dictionary catalog](dictionaries/CATALOG.md) covers **132 language and script variants** across 120 languages. Eight languages have built-in vocabulary. Download a dictionary for broader coverage or import your own word list.

<p align="center">
  <a href="macos/screenshots/mode.png"><img src="macos/screenshots/mode.png" width="49%" alt="Mode settings with automatic switching enabled for all apps"></a>
  <a href="macos/screenshots/dictionaries.png"><img src="macos/screenshots/dictionaries.png" width="49%" alt="English, Russian and Ukrainian dictionaries ready for offline use"></a>
</p>

## Get started

1. Open the notarized DMG, drag **Simba Switcher** to **Applications**, and launch it.
2. On first launch, **Settings → General** opens with no languages selected. Choose two to five keyboard layouts.
3. Accept the dictionary offers for more words and abbreviations, or choose **Download dictionaries…** to see all your languages together. Close Settings and follow the [permission prompts](macos/README.md#first-run).
4. Simba starts in **Manual** mode. Try **Right Option** after a word, or choose **Automatic** from the menu bar to let Simba switch as you type. You can change the shortcut in **Settings → Hotkey**.

Already using Simba? Choose **Check for Updates…** from the menu bar or leave automatic checks enabled.

## Privacy and app access

Simba supports the new **System & App Protection Override** controls in **Privacy & Security** on **macOS 27.3 and 27.4**. You can choose how much access to grant.

- **Selected apps only.** Choose **Add Apps**, select the apps you want, and set each to **Always**. If Simba needs **Input Monitoring**, it shows **!** in the menu bar and asks you to enable it. When you open a new app, Simba can walk you through adding it.
- **All apps.** Choose **Override System Protections** if you want Simba to work in every supported app. This grants full control of your Mac. [Apple explains what this permission allows](https://support.apple.com/en-us/149699).

**Your typing stays on your Mac.** Simba checks words locally and skips secure fields. It doesn’t need your photos or personal files to correct text. It uses the internet for app updates and dictionary downloads.

<p align="center">
  <img src="macos/screenshots/general.png" width="670" alt="First launch with three layouts to choose from and the Download dictionaries button">
</p>

[Setup and app-specific tips](macos/README.md#first-run) · [Keyboard shortcuts](macos/README.md#hotkey) · [Build from source](macos/README.md#build)

## To do

- [ ] **Windows version** — Simba is coming to Windows.
