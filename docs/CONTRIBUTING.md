## Contributing to Rise Player for macOS

### Getting started
Before contributing, you might want to check our [building instructions](BUILD.md), and get familiar with the codebase. This will likely reduce the amount of time spent on getting your contribution checked and/or done.

### Contributing guidelines
Contributing anytime is always welcome, but

1. We recommend you to look at the Issues tab on the repository and check the issues with labels like "triage approved", "help wanted", these are usually possible to do and verified by our team of collaborators. You are also welcome to contribute fixes/features that are not with these labels, but those will have a slightly lower priority than those with the labels.
2. In the code, follow the [Swift API Design Guidelines](https://www.swift.org/documentation/api-design-guidelines/) and the style of the files around it. For anything people see, follow Apple's [Human Interface Guidelines](https://developer.apple.com/design/human-interface-guidelines/).
3. If you are developing a new feature or fixing a bug, always check if there's an existing view or function for what you need before adding a new one.
4. Keep to the user interface here. Anything else, like the library, queue and playback, lives in [Rise Player Core](https://github.com/raynedotstudio/rise-player-core).
5. Please keep contributions as open as possible (i.e on a pull request, a fork), failing to do so might result in the resulting contribution being reverted.
6. Open an issue of your contribution before starting work on it. Your PR might get closed if there is no related issue.

### Guidelines for issues
1. Make sure the issue is reproducible after many attempts, and if the bug persists even after restart.
2. Label your issue correctly, and don't add labels like "triage approved" and "help wanted" because these are usually handled by the team.
3. Add screenshots/videos/mockups of your issue so that it becomes clearer.
4. Properly describe the bug/feature you are talking about, failing to do so for bugs might result in your issue being closed.
5. Add your version of Rise Player and macOS. You can copy both with the button beside the version in Settings > About.
6. If you are going to work on an issue, comment on it and say that you're going to work on it to prevent duplicated effort.
