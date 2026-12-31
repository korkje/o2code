import O2Core
#if HAS_COMPOSER
import Composer
#endif
#if HAS_FILES
import Files
#endif
#if HAS_TERMINAL
import Terminal
#endif
#if HAS_GIT
import Git
#endif
#if HAS_PULLREQUESTS
import PullRequests
#endif
#if HAS_USAGE
import Usage
#endif
#if HAS_PREFERENCES
import Preferences
#endif
#if HAS_PALETTE
import Palette
#endif

/// Adds the features this build has: every one in Package.swift, or those named in O2_ONLY.
enum Features {
  static func start() {
    BuiltIn.add(to: &Extensions.app)
    #if HAS_COMPOSER
    ComposerFeature.add(to: &Extensions.app)
    #endif
    #if HAS_FILES
    FilesFeature.add(to: &Extensions.app)
    #endif
    #if HAS_TERMINAL
    TerminalFeature.add(to: &Extensions.app)
    #endif
    #if HAS_GIT
    GitFeature.add(to: &Extensions.app)
    #endif
    #if HAS_PULLREQUESTS
    PullRequestsFeature.add(to: &Extensions.app)
    #endif
    #if HAS_USAGE
    UsageFeature.add(to: &Extensions.app)
    #endif
    #if HAS_PREFERENCES
    PreferencesFeature.add(to: &Extensions.app)
    #endif
    #if HAS_PALETTE
    PaletteFeature.add(to: &Extensions.app)
    #endif
  }
}
