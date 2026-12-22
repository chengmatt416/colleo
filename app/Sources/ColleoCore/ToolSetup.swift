import Foundation

/// Installing a coding tool and signing in to it, with the maker's own
/// installer and its own sign-in, in a Terminal window the user can read.
/// Colleo never sees a password or a token.
public enum ToolSetup {
    /// The maker's official installer (macOS and Linux).
    public static func installer(_ cli: AgentCLI) -> String {
        switch cli {
        case .claude: return "https://claude.ai/install.sh"
        case .codex: return "https://chatgpt.com/codex/install.sh"
        case .antigravity: return "https://antigravity.google/cli/install.sh"
        }
    }

    public static func toolName(_ cli: AgentCLI) -> String {
        switch cli {
        case .claude: return "Claude Code"
        case .codex: return "Codex"
        case .antigravity: return "AGY"
        }
    }

    static func signIn(_ cli: AgentCLI) -> String {
        switch cli {
        case .claude: return "claude auth login"
        case .codex: return "codex login"
        case .antigravity: return "agy login"
        }
    }

    /// Installs only what is missing, then signs in.
    public static func script(_ cli: AgentCLI) -> String {
        let name = toolName(cli)
        return """
        #!/bin/zsh
        # Written by Colleo. It installs \(name) with its maker's installer, then opens its own sign-in.
        path=("$HOME/.local/bin" /opt/homebrew/bin /usr/local/bin "$HOME"/.nvm/versions/node/*/bin(N) $path)
        clear
        if ! command -v \(cli.binary) >/dev/null 2>&1; then
          print "Installing \(name) from \(installer(cli))\\n"
          installer=$(mktemp) && curl -fsSL "\(installer(cli))" -o "$installer" && /bin/bash "$installer" </dev/null
          rm -f "$installer"
          rehash
        fi
        if ! command -v \(cli.binary) >/dev/null 2>&1; then
          print "\\n\(name) could not be installed. Check your internet connection, then press Set up in Colleo again."
          exit 1
        fi
        print "\\nSigning in to \(name). Finish on the page that opens in your browser.\\n"
        \(signIn(cli)) && print "\\nDone. You can close this window and go back to Colleo."
        """
    }

    /// What is left to do for one tool, in the order it happens.
    public enum Need: Equatable, Sendable { case nothing, signIn, install, checking }

    public static func need(_ account: AgentAccount?) -> Need {
        switch account {
        case .signedIn?, .apiKeyOnly?, .unknown?, .timedOut?: return .nothing
        case .signedOut?: return .signIn
        case .missing?: return .install
        case .checking?, nil: return .checking
        }
    }
}
