import Foundation

public enum Usage {
    /// Matches the `VERSION` file at the repository root; a test keeps them in step.
    public static let version = "0.1.0"

    public static func text(for topic: HelpTopic) -> String {
        switch topic {
        case .general: general
        case .list: """
            Usage: atlas list [--project <path>] [--json]

            List the skills in the library: name, source, agents, number of copies and whether the
            copies differ.

            Options:
              --project <path>   Also scan this project folder.
              --json             Print JSON only.

            """
        case .health: """
            Usage: atlas health [--project <path>] [--json] [--fail-on <severity>]

            Check the library and print findings grouped by severity (critical, warning, info).
            Works offline: update checks are not run.

            Options:
              --project <path>       Also scan this project folder.
              --json                 Print JSON only.
              --fail-on <severity>   Exit 1 when a finding of this severity or worse exists.
                                     One of: info, warning, critical.

            """
        case .lock: """
            Usage: atlas lock <verify|write> --project <path>

            Subcommands:
              verify   Compare the project with skills-atlas.lock.json and report drift.
              write    Write skills-atlas.lock.json into the project folder.

            Run “atlas lock <subcommand> --help” for options.

            """
        case .lockVerify: """
            Usage: atlas lock verify --project <path> [--json]

            Verify the project's skills-atlas.lock.json. Exits 1 on drift or when there is no
            lockfile. Changes nothing.

            Options:
              --project <path>   The project folder (required).
              --json             Print JSON only.

            """
        case .lockWrite: """
            Usage: atlas lock write --project <path>

            Write skills-atlas.lock.json into the project folder, replacing an existing lockfile.
            This is the only file it touches.

            Options:
              --project <path>   The project folder (required).

            """
        case .export: """
            Usage: atlas export inventory --output <path> [--format json|markdown]

            Subcommands:
              inventory   Write the library inventory to one file.

            """
        case .exportInventory: """
            Usage: atlas export inventory --output <path> [--format json|markdown]

            Write the library inventory to <path>. Refuses to replace an existing file, and writes
            nothing else.

            Options:
              --output <path>   File to create (required). Its folder must exist.
              --format <name>   json (default) or markdown.

            """
        }
    }

    private static let general = """
        Usage: atlas <command> [options]

        Inspect the Skills Atlas library from scripts and CI. Reads only; it never installs,
        removes or changes a skill, and makes no network requests.

        Commands:
          list              List the skills in the library
          health            Run library health checks
          lock verify       Verify a project's skills-atlas.lock.json
          lock write        Write a project's skills-atlas.lock.json
          export inventory  Write the library inventory to a file

        Options:
          --help, -h        Show help (also “atlas <command> --help”)
          --version         Show the version

        Exit codes:
          0  success
          1  a check failed (drift, or findings at or above --fail-on)
          2  usage error
          3  runtime error

        """
}
