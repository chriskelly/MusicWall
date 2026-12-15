# MusicWall

## Overview

MusicWall is an iOS app that integrates with Apple Music to help users curate and visualize their album collection.

## Screenshots
<p align="middle">
  <img src="docs/media/vinyl_animation_recording.GIF" width="200" />
  <img src="docs/media/list_view_screenshot.png" width="200" /> 
</p>

## Key Features

- **Apple Music Integration**: Full integration with Apple MusicKit API for searching and playing music
- **Dual Search Capability**: Search both your personal music library and the Apple Music catalog
- **Flexible Layouts**: Switch between grid and list views for different browsing experiences
- **Smart Sorting**: Sort albums by artist, title, or release year with ascending/descending options
- **Persistent Storage**: Album collections are saved locally using UserDefaults with backup recovery
- **One-Tap Playback**: Play albums directly from the app using SystemMusicPlayer

## Technical Highlights

### Architecture & Design Patterns
- **SwiftUI**: Modern declarative UI framework
- **Observable Pattern**: Using `@Observable` macro for reactive state management
- **MVVM-inspired**: Clean separation of concerns with view models and service layers

### Key Technologies
- **SwiftUI**: User interface framework
- **MusicKit**: Apple Music API integration

### Technical Implementation Details
- Image caching for optimized album artwork loading
- State management with SwiftUI's `@State` and `@Environment`
- Snackbar notifications for user feedback

## Project Structure

Layer responsibilities: [`AGENTS.md`](AGENTS.md#layers-and-folders). For the current file list, run `find MusicWall -name '*.swift'`.

## Requirements

Toolchain versions live with the project and CI: the deployment target and Swift version are in [`MusicWall.xcodeproj/project.pbxproj`](MusicWall.xcodeproj/project.pbxproj); the Xcode version is the `xcode-27` runner image used by the iOS workflows, which provides Xcode 27 and the iOS 27 SDK or newer ([`Scripts/check_ios_sdk.sh`](Scripts/check_ios_sdk.sh)); CI pins Ruby 4.0, and local Fastlane runs should use Ruby 4.0 to match ([`docs/ci.md`](docs/ci.md#ruby-toolchain)).

- Apple Music subscription (for catalog access)
- Apple Developer account (for MusicKit entitlements)

## CI/CD

GitHub Actions on `xcode-27` with Fastlane and [match](https://docs.fastlane.tools/actions/match/).

The three iOS workflows run [`Scripts/check_ios_sdk.sh`](Scripts/check_ios_sdk.sh) before Ruby; the TestFlight preview skips it when the PR carries `no-deploy` because it builds nothing. A failure means the runner image no longer provides the iOS 27 SDK — fix the runner image or label, never remove the gate.

Stages, triggers, and the `no-deploy` label: [`docs/ci.md`](docs/ci.md). Agent conventions: [`AGENTS.md`](AGENTS.md).

Local Fastlane (after `bundle install`):

```bash
bundle exec fastlane match appstore --readonly
bundle exec fastlane ci_build
bundle exec fastlane ci_tests
```

Shield: [![CC BY-NC-SA 4.0][cc-by-nc-sa-shield]][cc-by-nc-sa]

This work is licensed under a
[Creative Commons Attribution-NonCommercial-ShareAlike 4.0 International License][cc-by-nc-sa].

[![CC BY-NC-SA 4.0][cc-by-nc-sa-image]][cc-by-nc-sa]

[cc-by-nc-sa]: http://creativecommons.org/licenses/by-nc-sa/4.0/
[cc-by-nc-sa-image]: https://licensebuttons.net/l/by-nc-sa/4.0/88x31.png
[cc-by-nc-sa-shield]: https://img.shields.io/badge/License-CC%20BY--NC--SA%204.0-lightgrey.svg
