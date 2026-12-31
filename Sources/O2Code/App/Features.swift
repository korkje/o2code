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
#if HAS_ISSUES
import Issues
#endif
#if HAS_BROWSER
import Browser
#endif
#if HAS_WORKFLOWS
import Workflows
#endif
#if HAS_AGENTS
import Agents
#endif
#if HAS_VOICE
import Voice
#endif
#if HAS_VISUALS
import Visuals
#endif
#if HAS_HANDOFF
import Handoff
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
    #if HAS_ISSUES
    IssuesFeature.add(to: &Extensions.app)
    #endif
    #if HAS_BROWSER
    BrowserFeature.add(to: &Extensions.app)
    #endif
    #if HAS_WORKFLOWS
    WorkflowsFeature.add(to: &Extensions.app)
    #endif
    #if HAS_AGENTS
    AgentsFeature.add(to: &Extensions.app)
    #endif
    #if HAS_VOICE
    VoiceFeature.add(to: &Extensions.app)
    #endif
    #if HAS_VISUALS
    VisualsFeature.add(to: &Extensions.app)
    #endif
    #if HAS_HANDOFF
    HandoffFeature.add(to: &Extensions.app)
    #endif
  }
}
