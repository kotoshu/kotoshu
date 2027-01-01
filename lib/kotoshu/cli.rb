# frozen_string_literal: true

require "thor"

module Kotoshu
  # Command-line interface namespace.
  #
  # The entry class is {Cli} (driven by exe/kotoshu); helper
  # components — subcommands, the interactive reviewer, reporting and
  # directory walking — are autoloaded from cli/.
  module Cli
    # LAZY: CLI helper components (autoloaded on first reference)
    autoload :CacheCommand, "kotoshu/cli/cache_command"
    autoload :DictCommand, "kotoshu/cli/dict_command"
    autoload :GrammarCommand, "kotoshu/cli/grammar_command"
    autoload :L10nCommand, "kotoshu/cli/l10n_command"
    autoload :PostcorrectCommand, "kotoshu/cli/postcorrect_command"
    autoload :CompletionsCommand, "kotoshu/cli/completions_command"
    autoload :Errors, "kotoshu/cli/errors"
    autoload :NavigationManager, "kotoshu/cli/navigation_manager"
    autoload :DisplayFormatter, "kotoshu/cli/display_formatter"
    autoload :PersonalCommand, "kotoshu/cli/personal_command"
    autoload :InteractiveReviewer, "kotoshu/cli/interactive_reviewer"
    autoload :BatchReporter, "kotoshu/cli/batch_reporter"
    autoload :BaselineCommand, "kotoshu/cli/baseline_command"
    autoload :AutoSetup, "kotoshu/cli/auto_setup"
    autoload :StatusReport, "kotoshu/cli/status_report"
    autoload :LanguageResolver, "kotoshu/cli/language_resolver"
    autoload :ProgressReporter, "kotoshu/cli/progress_reporter"
    autoload :IgnoreMatcher, "kotoshu/cli/ignore_matcher"
    autoload :DirectoryWalker, "kotoshu/cli/directory_walker"
    autoload :DirectoryCheck, "kotoshu/cli/directory_check"
    autoload :GitDiff, "kotoshu/cli/git_diff"
    autoload :DiffCheck, "kotoshu/cli/diff_check"
    autoload :CommitMessage, "kotoshu/cli/commit_message"

    # Command-line interface for Kotoshu spell checker.
    #
    # Two-stage model:
    #   Stage 1 (slow, network): `kotoshu setup LANG` downloads/registers resources
    #   Stage 2 (instant, cache-only): `kotoshu check FILE` uses cached resources
    #
    # Exit codes:
    #   0 — no errors found / setup succeeded
    #   1 — spelling errors found
    #   2 — usage error (file not found, bad flags)
    #   3 — resource not set up / setup failure (network, integrity)
    #
    # Commands raise Errors::CliError subclasses; the dispatcher in .start
    # catches them and exits with the error's exit_status.
    class Cli < Thor
      class_option :language,
                   type: :string,
                   default: "auto",
                   desc: "Language code (auto, en, de, es, fr, pt, ru)",
                   aliases: ["-l"]

      class_option :format,
                   type: :string,
                   enum: %w[text json sarif],
                   default: "text",
                   desc: "Output format (text, json, sarif)",
                   aliases: ["-f"]

      class_option :interactive,
                   type: :boolean,
                   default: false,
                   desc: "Interactively review each error after check",
                   aliases: ["-i"]

      class_option :verbose,
                   type: :boolean,
                   default: false,
                   desc: "Enable verbose output",
                   aliases: ["-v"]

      desc "check [FILE] [DIR ...]", "Check spelling in files, directories, or stdin"
      long_desc <<~DESC
        Checks spelling in the given file (or stdin if no target is
        given). Cache-only — never downloads. Run `kotoshu setup LANG`
        first.

        Directory targets (plan 88): walks the tree and checks every
        file with a known text extension (md markdown asciidoc adoc
        txt rst mdx), unless --include/--exclude globs say otherwise.
        Hidden files and the .git, node_modules, vendor and target
        directories are always skipped, and .gitignore/.ignore files
        are honored (standard glob subset: *, **, ?, ! negation,
        trailing / for directories; the last matching pattern wins; a
        file inside an ignored directory cannot be re-included).
        Output is one section per file in text mode, and one combined
        JSON/SARIF document with per-file runs otherwise. Interactive
        mode is file-only.

        Developer workflow (issue #527):
          --diff REV[:REV2]   check only lines changed in `git diff -U0`
                              against REV (or in the REV..REV2 range); the
                              whole file still feeds the tokenizer so
                              offsets stay exact. With no FILE targets,
                              changed files with known text extensions
                              are checked (any changed file with --code).
          --staged            check only lines staged in the git index
                              (`git diff --cached -U0`); same narrowing
                              as --diff.
          --commit-msg FILE   check a commit-message file; git comment
                              lines and everything from the scissors line
                              down are ignored. --commit-conventions adds
                              opt-in subject length, imperative mood and
                              blank-line checks.

        Exit codes:
          0 — no errors
          1 — spelling errors found
          2 — usage error (bad flags, file not found)
          3 — language not set up (run `kotoshu setup LANG`)
      DESC
      method_option :baseline,
                    type: :string,
                    desc: "Baseline JSON file — errors it covers pass, only new errors fail (see `kotoshu baseline init`)"
      method_option :show_suppressed,
                    type: :boolean,
                    default: false,
                    desc: "List entries suppressed by inline directives or the baseline"
      method_option :include,
                    type: :array,
                    desc: "Check only files matching these globs (replaces the known-extension default; " \
                          "a glob without a slash matches the basename, with a slash the path from the root)"
      method_option :exclude,
                    type: :array,
                    desc: "Skip files matching these globs (always wins over --include and the extension default)"
      method_option :personal,
                    type: :boolean,
                    default: true,
                    desc: "Accept words from the personal dictionary (personal.dic); --no-personal flags them again"
      method_option :code,
                    type: :boolean,
                    default: false,
                    desc: "Code-aware mode: split identifiers (camelCase, snake_case, acronyms, digits) into words and check each part; " \
                          "acronyms, hex literals, hashes and URLs are skipped"
      method_option :profile,
                    type: :string,
                    desc: "Rule pack to check against in addition to spelling: plain, iso, oiml or legal (see docs/rule-packs.md)"
      method_option :rules,
                    type: :string,
                    desc: "A rule pack name (same as --profile) or a comma-separated list of rule ids"
      method_option :diff,
                    type: :string,
                    desc: "Check only lines changed in git diff -U0 against REV (or REV1:REV2 for a commit range)"
      method_option :staged,
                    type: :boolean,
                    default: false,
                    desc: "Check only lines staged in the git index (git diff --cached -U0)"
      method_option :commit_msg,
                    type: :string,
                    desc: "Check a commit-message file (git comment lines and the scissors section are ignored)"
      method_option :commit_conventions,
                    type: :boolean,
                    default: false,
                    desc: "With --commit-msg: also check opt-in commit conventions (subject length, imperative mood, blank line)"
      # Check spelling in files, directories, or stdin. Cache-only —
      # never downloads; run `kotoshu setup LANG` first. See the
      # command long description (kotoshu help check) for flags,
      # directory-mode semantics, and exit codes.
      #
      # @param targets [Array<String>] File(s) and/or directory(ies);
      #   empty reads stdin
      # @return [void]
      # @see Kotoshu.check
      def check(*targets)
        apply_configuration!
        return check_commit_msg if options[:commit_msg]

        return check_diff(targets) if options[:diff] || options[:staged]

        rule_selection # validate --profile / --rules before reading targets
        if targets.empty? || (targets.one? && File.file?(targets.first))
          check_single_file(targets.first)
        else
          check_targets(targets)
        end
      end

      desc "explain [TEXT]", "Explain edits in TEXT by error class (learner report, issue #526)"
      long_desc <<~DESC
        Prints a per-document learner report for TEXT (or a file path, or
        stdin when no text is given): counts by error class, each edit
        with offsets and before/after text, a short "why" per class, and
        the vocabulary band from the embedded Kelly frequency tiers
        (English only).

        Grammar edits come from the cached neural grammar model when one
        is present, otherwise from the bundled rule checker; spelling
        edits come from the cached dictionary when the language is set
        up. The classes are a teaching aid derived from model edit labels
        and rule IDs, not a graded rubric.

        Options:
          --format json   emit the documented JSON report shape
          --profile       append this report to the local learner profile
                          (~/.config/kotoshu/learner-profile.json; opt-in,
                          local only, no upload path)
          --model-dir DIR grammar model directory override
      DESC
      method_option :profile,
                    type: :boolean,
                    default: false,
                    desc: "Append this report to the local learner profile (~/.config/kotoshu/learner-profile.json)"
      method_option :model_dir,
                    type: :string,
                    desc: "Grammar model directory (default: <cache>/grammar/<language>)"
      # Explain the edits in TEXT as a learner report.
      #
      # @param text [String, nil] the text, a file path, or nil for stdin
      # @return [void]
      # @see Kotoshu.explain
      def explain(text = nil)
        apply_configuration!
        body, source = read_explain_input(text)
        language = explain_language
        report = Kotoshu.explain(
          body, language: language, model_dir: options[:model_dir],
                profile: options[:profile]
        )
        if options[:format] == "json"
          require "yeptris"
          puts Yeptris::JSON.dump(Kotoshu::Explain::Report.as_json(report), pretty: true)
        elsif options[:format] == "sarif"
          raise Errors::UsageError, "explain supports --format text or json"
        else
          puts explain_text(report, source)
        end
      end

      desc "fix [FILE|DIR ...]", "Apply safe spelling fixes in place (issue #527)"
      long_desc <<~DESC
        Applies the top spelling suggestion for non-word misspellings
        when its confidence clears a threshold, never touches a word on
        the personal dictionary, and leaves clean text byte-identical.
        Grammar edits are applied only with --grammar (the cached neural
        grammar model is required).

        Options:
          --dry-run       show the proposed fixes without writing files
          --diff          print a unified diff without writing files
                          (implies --dry-run)
          --grammar       also apply neural grammar edits
          --threshold N   confidence threshold for spelling fixes
                          (default 0.55)
          --format json   structured JSON patch (edits, skipped, diff)
          --code          code-aware identifier splitting (as in check)
      DESC
      method_option :dry_run,
                    type: :boolean,
                    default: false,
                    desc: "Show proposed fixes without writing files"
      method_option :diff,
                    type: :boolean,
                    default: false,
                    desc: "Print a unified diff without writing files (implies --dry-run)"
      method_option :grammar,
                    type: :boolean,
                    default: false,
                    desc: "Also apply neural grammar edits (requires a cached grammar model)"
      method_option :threshold,
                    type: :numeric,
                    default: 0.55,
                    desc: "Confidence threshold for spelling fixes (default 0.55)"
      method_option :code,
                    type: :boolean,
                    default: false,
                    desc: "Code-aware mode: split identifiers into words and check each part"
      method_option :model_dir,
                    type: :string,
                    desc: "Grammar model directory (with --grammar)"
      # Apply safe fixes to files or directories.
      #
      # @param targets [Array<String>] file and/or directory targets
      # @return [void]
      # @see Kotoshu::Fixer
      def fix(*targets)
        apply_configuration!
        raise Errors::UsageError, "fix needs at least one file or directory" if targets.empty?

        targets.each do |target|
          raise Errors::UsageError, "File not found: #{target}" unless File.exist?(target)
        end
        dry_run = options[:dry_run] || options[:diff]
        results = fix_target_files(targets).map { |path| fix_one_file(path, dry_run: dry_run) }
        if options[:format] == "json"
          require "yeptris"
          puts Yeptris::JSON.dump(fix_json_payload(results, dry_run: dry_run), pretty: true)
        elsif options[:format] == "sarif"
          raise Errors::UsageError, "fix supports --format text or json"
        else
          puts fix_text(results, dry_run: dry_run)
        end
      end

      desc "setup [LANGUAGE] [LANGUAGE ...]", "Set up languages (download or register local files)"
      long_desc <<~DESC
        Stage 1 of the two-stage model. Downloads spelling/frequency/model
        resources for the named language(s), or registers local .aff/.dic
        files you already have on disk. After setup, `kotoshu check` runs
        instantly with no network access.

        With no args, lists currently set up languages.

        Sources (one per invocation, applies to all listed languages):
          --aff FILE --dic FILE   use specific local Hunspell files
          --from DIR              look for {lang}.aff and {lang}.dic in DIR
          (neither)               download from kotoshu/dictionaries

        Examples:
          kotoshu setup en de fr                       # download from GitHub
          kotoshu setup en --want spelling,frequency   # also fetch Kelly list
          kotoshu setup en --model --tier mini         # model at the mini tier
          kotoshu setup en --typo                      # typo bi-encoder + full tier
          kotoshu setup en --aff /p/en.aff --dic /p/en.dic
          kotoshu setup en --from /usr/share/hunspell/
          kotoshu setup --force en                     # re-download
          kotoshu setup --list                         # show what's set up

        Exit codes:
          0 — every language set up successfully
          3 — at least one language failed (network down, integrity, etc.)
      DESC
      method_option :aff, type: :string, desc: "Path to local .aff file"
      method_option :dic, type: :string, desc: "Path to local .dic file"
      method_option :from, type: :string, desc: "Directory containing local .aff/.dic"
      method_option :frequency, type: :string, desc: "Path to local frequency.json"
      method_option :want,
                    type: :string,
                    default: "spelling",
                    desc: "Comma-separated: spelling,frequency,model"
      method_option :model,
                    type: :boolean,
                    default: false,
                    desc: "Fetch the ONNX model (shorthand for adding model to --want)"
      method_option :typo,
                    type: :boolean,
                    default: false,
                    desc: "Fetch the typo-retrieval pair (bi-encoder + full tier; needs a registry release carrying it)"
      method_option :tier,
                    type: :string,
                    desc: "Model tier: full, fluency, or mini (default: full)"
      method_option :force,
                    type: :boolean,
                    default: false,
                    desc: "Re-fetch even if already cached"
      method_option :strict,
                    type: :boolean,
                    default: false,
                    desc: "Re-raise on optional-resource failure during setup"
      method_option :list,
                    type: :boolean,
                    default: false,
                    desc: "List currently set up languages and exit"
      def setup(*languages)
        apply_configuration!

        if options[:list] || languages.empty?
          list_setup
          return
        end

        want = (options[:want] || "spelling").split(",").map(&:strip).map(&:to_sym)
        want << :model if options[:model] && !want.include?(:model)
        want << :typo if options[:typo] && !want.include?(:typo)
        opts = setup_source_options(languages)
        opts[:want] = want
        opts[:tier] = options[:tier].to_sym if options[:tier]
        opts[:force] = options[:force]
        opts[:strict] = options[:strict]

        results = languages.map do |lang|
          print "Setup #{lang}... "
          begin
            result = with_progress_reporter(label: lang) do
              Kotoshu.setup(lang, **opts)
            end
            describe_setup_result(result)
            { lang: lang, ok: true }
          rescue Kotoshu::Error, ArgumentError => e
            puts "FAIL: #{e.message}"
            { lang: lang, ok: false }
          end
        end

        failed = results.reject { |r| r[:ok] }
        puts "Set up #{results.size} language(s)."
        return if failed.empty?

        raise Errors::ResourceUnavailable,
              "failed to set up: #{failed.map { |r| r[:lang] }.join(', ')}"
      end

      # Back-compat alias. New code should use `setup`.
      desc "fetch LANGUAGE [LANGUAGE ...]", "Alias for `setup` (deprecated)", hide: true
      method_option :aff, type: :string, desc: "Path to local .aff file"
      method_option :dic, type: :string, desc: "Path to local .dic file"
      method_option :from, type: :string, desc: "Directory containing local .aff/.dic"
      method_option :frequency, type: :string, desc: "Path to local frequency.json"
      method_option :want,
                    type: :string,
                    default: "spelling",
                    desc: "Comma-separated: spelling,frequency,model"
      method_option :model,
                    type: :boolean,
                    default: false,
                    desc: "Fetch the ONNX model (shorthand for adding model to --want)"
      method_option :typo,
                    type: :boolean,
                    default: false,
                    desc: "Fetch the typo-retrieval pair (bi-encoder + full tier; needs a registry release carrying it)"
      method_option :tier,
                    type: :string,
                    desc: "Model tier: full, fluency, or mini (default: full)"
      method_option :force,
                    type: :boolean,
                    default: false,
                    desc: "Re-fetch even if already cached"
      method_option :strict,
                    type: :boolean,
                    default: false,
                    desc: "Re-raise on optional-resource failure during setup"
      method_option :list,
                    type: :boolean,
                    default: false,
                    desc: "List currently set up languages and exit"
      # Deprecated alias for {#setup} (kept hidden from help output).
      #
      # @param languages [Array<String>] One or more language codes
      # @return [void]
      # @see #setup
      def fetch(*languages)
        setup(*languages)
      end

      desc "dict SUBCOMMAND", "Dictionary operations"
      subcommand "dict", DictCommand

      desc "grammar SUBCOMMAND", "Neural grammar correction (fetch models, correct text)"
      subcommand "grammar", GrammarCommand

      desc "l10n SUBCOMMAND", "Localization catalog QA (spelling, placeholders, glossary, punctuation)"
      subcommand "l10n", L10nCommand

      desc "cache SUBCOMMAND", "Cache management"
      subcommand "cache", CacheCommand

      desc "personal SUBCOMMAND", "Personal dictionary management"
      subcommand "personal", PersonalCommand

      desc "completions SUBCOMMAND", "Emit shell completion scripts"
      subcommand "completions", CompletionsCommand
      desc "baseline SUBCOMMAND", "CI baseline management (see `check --baseline`)"
      subcommand "baseline", BaselineCommand

      desc "postcorrect [TEXT]", "Post-correct ASR transcripts or OCR text"
      long_desc <<~DESC
        Corrects TEXT (or stdin, or the file given by --file) for the given
        --source (asr or ocr) and --language. Prints the corrected text, or
        the full result with per-token edits (offsets, confidence,
        alternatives) with --format json, or a SARIF 2.1.0 document with
        --format sarif.

        Applies script-aware tokenisation, an original OCR confusion table,
        cross-script look-alike normalisation, dictionary-gated diacritic
        restoration for fr, de, es, vi, tr and pl, the dictionary edit
        sweep, and dictionary-gated token splits and joins. Only tokens
        that are not in the dictionary are changed: real-word corrections
        are disabled because no calibrated contextual layer is shipped, and
        there is no punctuation restoration.

        The dictionary defaults to the set-up language dictionary (run
        `kotoshu setup LANG`); --dictionary takes a plain word list
        instead.

        Exit codes: 0 — success, 2 — usage error, 3 — language dictionary
        not set up.
      DESC
      method_option :source,
                    type: :string,
                    default: nil,
                    desc: "Input source: asr or ocr (required)"
      method_option :dictionary,
                    type: :string,
                    default: nil,
                    desc: "Plain word-list dictionary file (default: the set-up language dictionary)"
      method_option :vocabulary,
                    type: :string,
                    default: nil,
                    desc: "Protected terms file (one term per line; never corrected)"
      method_option :file,
                    type: :string,
                    default: nil,
                    desc: "Read input from a file instead of TEXT or stdin"
      method_option :max_edits,
                    type: :numeric,
                    default: 2,
                    desc: "Maximum edit distance for the dictionary edit sweep"
      method_option :edit_sweep,
                    type: :boolean,
                    default: true,
                    desc: "Run the dictionary edit sweep (--no-edit-sweep limits to table and diacritic fixes)"
      method_option :frequency_ranked,
                    type: :boolean,
                    default: false,
                    desc: "Treat --dictionary word order as a frequency ranking (most frequent first) when breaking OCR candidate ties"
      # Post-correct ASR or OCR text; prints the corrected text, JSON or
      # SARIF. See the command long description for flags and limits.
      #
      # @param text [String, nil] input text (stdin or --file when nil)
      # @return [void]
      def postcorrect(text = nil)
        puts PostcorrectCommand.new(options).run(text)
      end

      desc "mcp", "Run the Model Context Protocol server on stdio"
      long_desc <<~DESC
        Speaks the Model Context Protocol over stdin/stdout so an agent
        or editor can call Kotoshu's local spelling, suggestion, neural
        grammar correction and language detection tools. The same
        server is installed as `kotoshu-mcp`. Messages are
        newline-delimited JSON-RPC 2.0; diagnostics go to stderr.
      DESC
      # Start the MCP stdio server (see Kotoshu::Mcp::Server).
      #
      # @return [void]
      def mcp
        Kotoshu::Mcp::Server.new.run
      end

      desc "status", "Show setup, cache, and runtime status"
      long_desc <<~DESC
        Prints a snapshot of the kotoshu installation: which languages are
        set up (with per-resource status), cache disk usage, audit log path,
        default language, offline flag, and whether onnxruntime is loaded.

        With --json, emits the same report as a JSON object for tooling.
      DESC
      method_option :json,
                    type: :boolean,
                    default: false,
                    desc: "Emit the report as JSON"
      # Print a snapshot of the installation: set-up languages with
      # per-resource status, cache disk usage, audit log, default
      # language, and whether onnxruntime is loaded. `--json` emits
      # the same report as one JSON object.
      #
      # @return [void]
      def status
        report = StatusReport.build(version: Kotoshu::VERSION)
        if options[:json]
          puts status_json(report)
        else
          puts status_text(report)
        end
      end

      desc "version", "Show version information"
      # Print the kotoshu and Ruby versions (also via `--version`).
      #
      # @return [void]
      def version
        puts "Kotoshu version #{Kotoshu::VERSION}"
        puts "Ruby #{RUBY_VERSION}"
      end

      map %w[--version -V] => :version

      # Dispatch entry point — bypasses Thor's start rescue so we can honor
      # exit_status from Errors::CliError subclasses. Thor::Error still falls
      # back to exit 1 for framework-level errors (bad flags, etc.).
      #
      # ResourceNotSetupError from the strict two-stage model is intercepted
      # by {.dispatch_with_auto_setup}: AutoSetup asks the user once, then we
      # retry the dispatch. In non-TTY or offline mode AutoSetup returns nil,
      # the error is converted to Errors::ResourceUnavailable (exit 3), and
      # {.start} handles it with the other Errors::CliError subclasses.
      def self.start(given_args = ARGV, config = {})
        config[:shell] ||= Thor::Base.shell.new
        dispatch_with_auto_setup(given_args, config)
      rescue Errors::CliError => e
        warn "Error: #{e.message}"
        exit e.exit_status
      rescue Thor::Error => e
        warn e.message
        exit 1
      end

      # Dispatch the CLI, retrying through AutoSetup when a language is not
      # set up yet. Kept out of {.start}'s rescue clauses so the
      # Errors::CliError raised for a declined or non-TTY setup is caught
      # by {.start}: an exception raised inside a rescue clause bypasses
      # sibling rescue clauses and escapes as an uncaught Ruby error
      # (issue #542).
      #
      # @param given_args [Array<String>] CLI arguments
      # @param config [Hash] Thor configuration
      # @return [void]
      def self.dispatch_with_auto_setup(given_args, config)
        # The grammar and l10n subcommands own --language/--locale and
        # --format: hand them the remaining args directly so the top-level
        # class options of the same name do not consume them. Invoking the
        # Thor subcommand method keeps the error path (CliError exit codes).
        if given_args.first == "grammar"
          return new.grammar(*given_args[1..])
        end
        if given_args.first == "l10n"
          return new.l10n(*given_args[1..])
        end

        dispatch(nil, given_args.dup, nil, config)
      rescue Kotoshu::ResourceNotSetupError => e
        raise Errors::ResourceUnavailable, e.message unless AutoSetup.new.call(e)

        retry
      end

      def self.exit_on_failure?
        false
      end

      private

      def apply_configuration!
        Kotoshu::Configuration.reset
        cfg = Kotoshu::Configuration.instance
        cfg.default_language = options[:language] if options[:language] && options[:language] != "auto"
        # `kotoshu check --no-personal` opts out of the personal
        # dictionary for this run (plan 105). Other commands do not
        # declare the flag, so options[:personal] is nil there.
        cfg.personal_dictionary = options[:personal] unless options[:personal].nil?
      end

      # Install a ProgressReporter on Configuration.download_reporter
      # for the duration of the block, then restore the prior value.
      # The reporter writes to $stderr; in non-TTY contexts it still
      # emits periodic line messages so CI logs show progress.
      def with_progress_reporter(label:)
        prior = Kotoshu.configuration.download_reporter
        Kotoshu.configuration.download_reporter = ProgressReporter.new(
          output: $stderr,
          label: label
        )
        yield
      ensure
        Kotoshu.configuration.download_reporter = prior
      end

      def status_text(report)
        lines = []
        lines << "Kotoshu #{report.version}"
        lines << ""

        lines << "Setup:"
        if report.resources.empty?
          lines << "  (no languages set up — run `kotoshu setup LANG`)"
        else
          report.resources.each do |r|
            mark = r.available ? "✓" : "✗"
            size = r.available ? StatusReport.format_bytes(r.size_bytes) : "—"
            when_str = r.cached_at ? "cached #{r.cached_at.strftime('%Y-%m-%d')}" : ""
            lines << format("  %-4s %-10s %s  %s%s",
                            r.language, r.resource, mark, size,
                            when_str.empty? ? "" : ", #{when_str}")
          end
        end
        lines << ""

        lines << "Cache:"
        lines << "  Path           #{report.cache_path}"
        lines << "  Size           #{StatusReport.format_bytes(report.cache_size_bytes)}"
        lines << "  Languages      #{report.languages_setup.size}"
        lines << ""

        lines << "Semantic:"
        onnx_state = report.onnx_loaded ? "loaded" : "not loaded (gem install onnxruntime to enable)"
        lines << "  onnxruntime    #{onnx_state}"
        active_models = report.languages_with_model
        models_str = active_models.empty? ? "0" : "#{active_models.size} (#{active_models.join(', ')})"
        lines << "  Active models  #{models_str}"
        lines << ""

        lines << "Other:"
        lines << if report.audit_log_path
                   "  Audit log      #{report.audit_log_path} (#{StatusReport.format_bytes(report.audit_log_size_bytes)})"
                 else
                   "  Audit log      (none yet — created on first audited operation)"
                 end
        lines << "  Default lang   #{report.default_language || '(none)'}"
        lines << "  Offline mode   #{report.offline ? 'yes' : 'no'}"
        lines.join("\n")
      end

      def status_json(report)
        require "yeptris"

        payload = {
          version: report.version,
          setup: report.resources.map do |r|
            {
              language: r.language,
              resource: r.resource.to_s,
              available: r.available,
              size_bytes: r.size_bytes,
              cached_at: r.cached_at&.iso8601
            }
          end,
          cache: {
            path: report.cache_path,
            size_bytes: report.cache_size_bytes,
            languages: report.languages_setup.size
          },
          semantic: {
            onnxruntime_loaded: report.onnx_loaded,
            active_models: report.languages_with_model
          },
          audit_log: report.audit_log_path && {
            path: report.audit_log_path,
            size_bytes: report.audit_log_size_bytes
          },
          default_language: report.default_language,
          offline: report.offline
        }
        Yeptris::JSON.dump(payload, pretty: true)
      end

      # Load the --baseline file and apply it to +result+ (count-based
      # semantics; see Kotoshu::Baseline). Returns nil when no baseline
      # was given.
      def apply_baseline(result, source)
        store = check_baseline_store
        return nil unless store

        store.apply(result, file: source)
      end

      # The --baseline file's store, loaded once per invocation.
      def check_baseline_store
        path = options[:baseline]
        return nil unless path

        @check_baseline_store ||= begin
          raise Errors::UsageError, "Baseline file not found: #{path}" unless File.exist?(path)

          Kotoshu::Baseline::Store.load(path)
        end
      rescue Errors::UsageError
        raise
      rescue StandardError => e
        raise Errors::UsageError, "Invalid baseline file #{path}: #{e.message}"
      end

      # Baseline-covered occurrences in the single-file path skip the
      # suggestion sweep too (plan 116) — same budget the directory
      # runner builds per file.
      def single_file_filter(source)
        store = check_baseline_store
        store&.suggestions_filter_for(source)
      end

      def read_target(target)
        if target.nil?
          [$stdin.read, "<stdin>"]
        elsif File.exist?(target)
          [File.read(target, encoding: Kotoshu.configuration.encoding), target]
        else
          raise Errors::UsageError, "File not found: #{target}"
        end
      end

      def run_check(text, suggestions_filter: nil, source: nil)
        language = resolve_language(text)
        spellchecker = Kotoshu.spellchecker_for(language)
        result = spellchecker.check(text, suggestions_filter: suggestions_filter, code: options[:code])
        attach_rule_findings(result, text, language, source)
      rescue Kotoshu::DictionaryNotFoundError => e
        raise Errors::ResourceUnavailable, e.message
      end

      # Resolve the --profile / --rules selection once per invocation.
      # Returns nil when neither option was given. Raises UsageError for
      # an unknown pack or rule id.
      def rule_selection
        return @rule_selection if defined?(@rule_selection)

        raw_profile = options[:profile]
        raw_rules = options[:rules]
        @rule_selection = nil
        return @rule_selection if raw_profile.nil? && raw_rules.nil?

        begin
          if raw_profile
            Kotoshu::Grammar::RulePacks.load(raw_profile)
            @rule_selection = { profile: raw_profile.to_s, rules: nil, label: raw_profile.to_s }
          elsif Kotoshu::Grammar::RulePacks.pack?(raw_rules)
            Kotoshu::Grammar::RulePacks.load(raw_rules)
            @rule_selection = { profile: raw_rules.to_s, rules: nil, label: raw_rules.to_s }
          else
            ids = raw_rules.split(",").map(&:strip).reject(&:empty?)
            rules = Kotoshu::Grammar::RulePacks.resolve(ids)
            @rule_selection = { profile: nil, rules: rules, label: "rules:#{ids.join(',')}" }
          end
        rescue Kotoshu::Grammar::UnknownProfileError, Kotoshu::Grammar::UnknownRuleError => e
          raise Errors::UsageError, e.message
        end
        @rule_selection
      end

      # Run the selected rule pack over +text+ and attach the findings
      # (and any readability report) to the spelling result's metadata.
      def attach_rule_findings(result, text, language, source)
        selection = rule_selection
        return result unless selection

        format = rules_format_for(source, text)
        checker = begin
          Kotoshu::Grammar::Checker.new(
            language: language, profile: selection[:profile],
            rules: selection[:rules], format: format
          )
        rescue Kotoshu::Grammar::UnknownProfileError => e
          raise Errors::UsageError, e.message
        end
        outcome = checker.result(text)
        result.metadata[:rule_profile] = selection[:label]
        result.metadata[:rule_findings] = outcome[:findings]
        result.metadata[:rule_descriptors] = checker.rules.map do |rule|
          {
            "id" => rule.id,
            "name" => rule.respond_to?(:name) ? rule.name : nil,
            "category" => rule.category,
            "severity" => rule.respond_to?(:severity) && rule.severity ? rule.severity : "warning",
            "message" => rule.message,
            "rationale" => rule.respond_to?(:rationale) ? rule.rationale : nil,
            "wcag" => rule.respond_to?(:wcag) ? rule.wcag : nil
          }
        end
        result.metadata[:readability] = outcome[:readability] if outcome[:readability]
        result
      end

      # Document format for the rule pack: AsciiDoc sources are checked
      # on their prose only; stdin is sniffed; everything else is plain.
      def rules_format_for(source, _text)
        return :auto if source.nil? || source == "<stdin>"

        ext = File.extname(source.to_s).downcase
        return :asciidoc if %w[.adoc .asciidoc].include?(ext)
        return :markdown if %w[.md .markdown .mdx].include?(ext)

        :plain
      end

      # Rule findings attached to a result (empty without a profile).
      def rule_findings_for(result)
        Array(result.metadata[:rule_findings])
      end

      def resolve_language(text)
        result = LanguageResolver.new(
          flag_value: options[:language],
          default_language: Kotoshu.configuration.default_language
        ).resolve(text: text)

        warn "# #{result.note}" if result.note
        result.language
      end

      def setup_source_options(languages)
        opts = {}
        if options[:aff] || options[:dic]
          raise Errors::UsageError, "--aff and --dic require exactly one language" unless languages.size == 1

          raise Errors::UsageError, "--aff and --dic must both be given" unless options[:aff] && options[:dic]

          opts[:aff] = options[:aff]
          opts[:dic] = options[:dic]
        elsif options[:from]
          opts[:from] = options[:from]
        end
        opts[:frequency] = options[:frequency] if options[:frequency]
        opts
      end

      def describe_setup_result(result)
        spelling = result.spelling || "skipped"
        frequency = result.frequency || "skipped"
        model = result.model || "skipped"
        model += " (#{result.model_tier} tier)" if result.model && result.model_tier
        typo = result.typo || "skipped"
        source = result.source
        puts "OK (spelling: #{spelling}, frequency: #{frequency}, model: #{model}, " \
             "typo: #{typo}, source: #{source})"
      end

      def list_setup
        langs = Kotoshu.languages_setup
        if langs.empty?
          puts "No languages set up. Run `kotoshu setup LANG` to add one."
          return
        end

        puts "Set up languages:"
        langs.each do |lang|
          parts = []
          parts << "spelling" if Kotoshu::ResourceManager.setup?(lang)
          parts << "frequency" if Kotoshu::ResourceManager.setup?(lang, resource: :frequency)
          parts << "model" if Kotoshu::ResourceManager.setup?(lang, resource: :model, tier: :any)
          parts << "typo" if Kotoshu::ResourceManager.setup?(lang, resource: :typo)
          # Plan 139: surface the prebuilt matrix so a silent derive
          # path is visible from `kotoshu setup --list`.
          parts << "typo-matrix" if Kotoshu::ResourceManager.setup?(lang, resource: :typo_matrix)
          # languages_setup is looser than setup? (TTL/metadata edge
          # cases); fall back to the bare code when nothing verifies so
          # we never print an empty "lang: " line.
          puts(parts.empty? ? "  #{lang}" : "  #{lang}: #{parts.join(', ')}")
        end
      end

      def display_result(result, source, application: nil)
        case options[:format]
        when "json"
          puts format_as_json(result, source, application: application)
        when "sarif"
          puts format_as_sarif(result, source, application: application,
                                               include_suppressed: options[:show_suppressed])
        else
          puts format_as_text(result, source, application: application)
        end
      end

      def format_as_text(result, source, application: nil)
        lines = []
        rule_findings = rule_findings_for(result)
        if result.success? && rule_findings.empty?
          lines << "OK #{source} (#{result.word_count} words, no errors)"
        else
          if rule_findings.empty?
            lines << "FAIL #{source} (#{result.error_count} errors)"
          else
            noun = rule_findings.size == 1 ? "finding" : "findings"
            lines << "FAIL #{source} (#{result.error_count} spelling errors, #{rule_findings.size} rule #{noun})"
          end
          result.each_error do |error|
            suggestions_str = if error.has_suggestions?
                                " -> #{error.top_suggestions(3).join(', ')}"
                              else
                                ""
                              end
            lines << "  #{error.word}#{suggestions_str}"
          end
          rule_findings.each { |finding| lines << "  #{format_rule_finding(finding)}" }
        end
        if application && application.suppressed_count.positive?
          lines << "#{application.suppressed_count} error(s) suppressed by baseline"
        end
        if application && application.stale_count.positive?
          noun = application.stale_count == 1 ? "entry" : "entries"
          lines << "Baseline: #{application.stale_count} stale #{noun} (no longer present) - " \
                   "refresh with `kotoshu baseline init`"
        end
        if options[:show_suppressed] && result.suppressed_count.positive?
          result.suppressed_errors.each do |error|
            lines << "  suppressed [#{error.suppressed_by}]: #{error.word}"
          end
        end
        lines.join("\n")
      end

      # Documented machine-readable shape (see CHANGELOG): top-level
      # `success`/`wordCount`/`errorCount`/`uniqueErrorCount`/`errors`/
      # `source`. The derived top-level keys are composed here in the
      # presenter; each error element serializes through lutaml-model
      # (WordResult) so no hand-rolled model serialization exists.
      def format_as_json(result, source, application: nil)
        require "yeptris"
        payload = result_json_fields(result, source)
        payload["baseline"] = baseline_json_fields(application) if application
        Yeptris::JSON.dump(payload, pretty: true)
      end

      # One text line for a rule finding.
      def format_rule_finding(finding)
        location = finding[:line] ? "line #{finding[:line]}, column #{finding[:column]}: " : ""
        suggestions = Array(finding[:suggestions])
        hint = suggestions.empty? ? "" : " -> #{suggestions.first(3).join(', ')}"
        "[#{finding[:rule_id]}] #{location}#{finding[:message]}#{hint}"
      end

      # JSON shape of a rule finding (snake_case keys match the
      # Kotoshu.grammar_check API).
      def rule_finding_json(finding)
        document = {
          "rule_id" => finding[:rule_id],
          "category" => finding[:type] || finding[:category],
          "severity" => finding[:severity] || "warning",
          "message" => finding[:message],
          "target_word" => finding[:target_word],
          "start_offset" => finding[:start_offset],
          "end_offset" => finding[:end_offset],
          "line" => finding[:line],
          "column" => finding[:column],
          "suggestions" => Array(finding[:suggestions]),
          "sentence" => finding[:sentence]
        }
        document["rationale"] = finding[:rationale] if finding[:rationale]
        document["wcag"] = finding[:wcag] if finding[:wcag]
        document
      end

      # Per-result JSON fields shared by single-file and directory
      # output.
      def result_json_fields(result, source)
        rule_findings = rule_findings_for(result)
        fields = {
          "success" => result.success? && rule_findings.empty?,
          "wordCount" => result.word_count,
          "errorCount" => result.error_count,
          "uniqueErrorCount" => result.unique_error_count,
          "errors" => result.errors.map { |err| Models::Result::WordResult.as_json(err) },
          "suppressedCount" => result.suppressed_count,
          "suppressedErrors" => result.suppressed_errors.map do |err|
            Models::Result::WordResult.as_json(err)
          end,
          "source" => source
        }
        if result.metadata.key?(:rule_findings)
          fields["profile"] = result.metadata[:rule_profile]
          fields["ruleFindingCount"] = rule_findings.size
          fields["ruleFindings"] = rule_findings.map { |f| rule_finding_json(f) }
          fields["readability"] = result.metadata[:readability] if result.metadata[:readability]
        end
        fields
      end

      # Baseline block for the JSON output.
      def baseline_json_fields(application)
        {
          "suppressedCount" => application.suppressed_count,
          "staleCount" => application.stale_count
        }
      end

      def format_as_sarif(result, source, application: nil, include_suppressed: false)
        Yeptris::JSON.dump(
          sarif_document([
                           sarif_run(result, source,
                                     application: application, include_suppressed: include_suppressed)
                         ]),
          pretty: true
        )
      end

      # The SARIF tool/driver descriptor, shared by every run. The
      # spelling rule is always first; active rule-pack rules follow.
      def sarif_tool(rule_descriptors = [])
        rules = [
          {
            "id" => "kotoshu/spelling",
            "name" => "SpellingError",
            "shortDescription" => {
              "text" => "Word not found in the active dictionary."
            }
          }
        ]
        Array(rule_descriptors).each { |descriptor| rules << sarif_rule_descriptor(descriptor) }
        {
          "driver" => {
            "name" => "kotoshu",
            "version" => Kotoshu::VERSION,
            "informationUri" => "https://github.com/kotoshu/kotoshu",
            "rules" => rules
          }
        }
      end

      # SARIF reporting descriptor for one rule-pack rule.
      def sarif_rule_descriptor(descriptor)
        properties = {}
        properties["category"] = descriptor["category"] if descriptor["category"]
        properties["severity"] = descriptor["severity"] if descriptor["severity"]
        properties["rationale"] = descriptor["rationale"] if descriptor["rationale"]
        properties["wcag"] = descriptor["wcag"] if descriptor["wcag"]
        rule = {
          "id" => descriptor["id"],
          "name" => descriptor["name"] || descriptor["id"],
          "shortDescription" => { "text" => descriptor["message"].to_s }
        }
        rule["properties"] = properties unless properties.empty?
        rule
      end

      # Wrap runs into one SARIF 2.1.0 document. Directory mode emits
      # one run per file (plan 88).
      def sarif_document(runs)
        require "yeptris"
        {
          "version" => "2.1.0",
          "$schema" => "https://json.schemastore.org/sarif-2.1.0.json",
          "runs" => runs
        }
      end

      # Build one SARIF run for a single file result.
      def sarif_run(result, source, application: nil, include_suppressed: false)
        results = result.errors.map { |err| sarif_result_for(err, source, level: "warning") }
        if application
          result.suppressed_errors
            .select { |err| err.suppressed_by == Models::Result::WordResult::SUPPRESSED_BY_BASELINE }
            .each { |err| results << sarif_result_for(err, source, level: "note", suppressed_by: "baseline") }
        end
        if include_suppressed
          result.suppressed_errors
            .select { |err| err.suppressed_by == Models::Result::WordResult::SUPPRESSED_BY_INLINE }
            .each { |err| results << sarif_result_for(err, source, level: "note", suppressed_by: "inline") }
        end
        rule_findings_for(result).each do |finding|
          results << sarif_rule_result_for(finding, source)
        end
        run = { "tool" => sarif_tool(result.metadata[:rule_descriptors]), "results" => results }
        properties = {}
        properties["profile"] = result.metadata[:rule_profile] if result.metadata[:rule_profile]
        properties["readability"] = result.metadata[:readability] if result.metadata[:readability]
        run["properties"] = properties unless properties.empty?
        run
      end

      # SARIF result for a rule-pack finding, carrying the advisory
      # guideline relation (WCAG) in its properties when the rule has one.
      def sarif_rule_result_for(finding, source)
        level = finding[:severity].to_s == "error" ? "error" : "warning"
        region = {
          "charOffset" => finding[:start_offset] || 0,
          "charLength" => ((finding[:end_offset] || 0) - (finding[:start_offset] || 0)) + 1
        }
        if finding[:line]
          region["startLine"] = finding[:line]
          region["startColumn"] = finding[:column]
        end
        result = {
          "ruleId" => finding[:rule_id],
          "level" => level,
          "message" => { "text" => finding[:message].to_s },
          "locations" => [
            {
              "physicalLocation" => {
                "artifactLocation" => { "uri" => source_for_sarif(source) },
                "region" => region
              }
            }
          ]
        }
        properties = {}
        properties["severity"] = finding[:severity] if finding[:severity]
        properties["category"] = finding[:type] || finding[:category] if finding[:type] || finding[:category]
        properties["rationale"] = finding[:rationale] if finding[:rationale]
        properties["wcag"] = finding[:wcag] if finding[:wcag]
        properties["suggestions"] = Array(finding[:suggestions]) unless Array(finding[:suggestions]).empty?
        result["properties"] = properties unless properties.empty?
        result
      end

      # Build one SARIF result object for +err+. Suppressed entries carry a
      # suppressions entry (kind external / status accepted) so SARIF
      # consumers show them as suppressed rather than dropped (plan 82).
      def sarif_result_for(err, source, level:, suppressed_by: nil)
        suggestions = err.top_suggestions(3)
        suggestion_text = suggestions.empty? ? "" : " Suggestions: #{suggestions.join(', ')}"
        result = {
          "ruleId" => "kotoshu/spelling",
          "level" => level,
          "message" => {
            "text" => "'#{err.word}' is not in the dictionary.#{suggestion_text}"
          },
          "locations" => [
            {
              "physicalLocation" => {
                "artifactLocation" => { "uri" => source_for_sarif(source) },
                "region" => {
                  "charOffset" => err.position || 0,
                  "charLength" => err.word.length
                }
              }
            }
          ]
        }
        if suppressed_by
          result["suppressions"] = [
            { "kind" => "external", "status" => "accepted", "justification" => suppressed_by }
          ]
        end
        result
      end

      def source_for_sarif(source)
        source == "<stdin>" ? "stdin" : source
      end

      def interactive_review(result, source)
        errors = result.errors
        return if errors.empty?

        index = 0
        accepted = {}
        skipped = Set.new

        puts
        puts "Interactive review: #{errors.size} error(s) in #{source}"
        puts "Commands: [1-9] accept, [s] skip, [n]/Enter next, [p] prev, [l] list, [q] quit"

        while index < errors.size
          err = errors[index]
          puts
          puts "[#{index + 1}/#{errors.size}] '#{err.word}' (offset #{err.position || '?'})"
          suggestions = err.top_suggestions(9)
          if suggestions.empty?
            puts "  (no suggestions)"
          else
            suggestions.each_with_index { |s, i| puts "  [#{i + 1}] #{s}" }
          end
          print "> "
          input = $stdin.gets
          break if input.nil?

          input = input.chomp.downcase

          case input
          when "q"
            puts "Quitting review."
            break
          when "n", ""
            index += 1
          when "p"
            index = [index - 1, 0].max
          when "l"
            errors.each_with_index do |e, i|
              marker = if accepted.key?(i)
                         "✓"
                       elsif skipped.include?(i)
                         "s"
                       else " "
                       end
              puts "  #{marker} #{i + 1}. #{e.word}"
            end
          when "s"
            skipped << index
            index += 1
          when /\A[1-9]\z/
            choice = input.to_i - 1
            suggestion = suggestions[choice]
            if suggestion
              accepted[index] = suggestion
              Kotoshu::Personalization.record_accept(err.word, suggestion)
              puts "  → '#{err.word}' → '#{suggestion}' (recorded)"
              index += 1
            else
              puts "  No suggestion at that number."
            end
          else
            puts "  Unknown command."
          end
        end

        puts
        puts "Review complete: #{accepted.size} accepted, #{skipped.size} skipped, " \
             "#{errors.size - accepted.size - skipped.size} unhandled."
        puts "Note: 0.3 records decisions but does not rewrite source files." unless accepted.empty?
      end

      # ---- Developer workflow helpers (issue #527) ----

      # Diff-aware check: report only errors on changed lines.
      def check_diff(targets)
        raise Errors::UsageError, "use either --diff or --staged" if options[:diff] && options[:staged]

        targets.each do |target|
          raise Errors::UsageError, "File not found: #{target}" unless File.exist?(target)
        end

        if options[:baseline] && !File.exist?(options[:baseline])
          raise Errors::UsageError, "Baseline file not found: #{options[:baseline]}"
        end

        check_baseline_store if options[:baseline]

        info = begin
          GitDiff.changed_lines(cwd: Dir.pwd, range: options[:diff], staged: options[:staged])
        rescue GitDiff::GitError => e
          raise Errors::UsageError, e.message
        end

        runner = DiffCheck.new(
          root: info[:root], lines: info[:lines], check: method(:run_check),
          targets: targets, baseline_path: options[:baseline],
          include_globs: Array(options[:include]), exclude_globs: Array(options[:exclude]),
          all_files: options[:code]
        )
        runner.run
        if runner.file_count.zero?
          display_empty_diff
          return
        end
        display_directory_result(runner)
        exit 1 if runner.failed?
      end

      def display_empty_diff
        case options[:format]
        when "json"
          require "yeptris"
          puts Yeptris::JSON.dump(
            {
              "success" => true, "fileCount" => 0, "wordCount" => 0,
              "errorCount" => 0, "suppressedCount" => 0, "files" => []
            }, pretty: true
          )
        when "sarif"
          require "yeptris"
          puts Yeptris::JSON.dump(sarif_document([]), pretty: true)
        else
          puts "No changed lines to check"
        end
      end

      # Commit-message check (and the opt-in convention tier).
      def check_commit_msg
        if options[:diff] || options[:staged]
          raise Errors::UsageError, "use one of --commit-msg, --diff, or --staged"
        end

        path = options[:commit_msg]
        raise Errors::UsageError, "File not found: #{path}" unless File.file?(path)

        raw = File.read(path, encoding: Kotoshu.configuration.encoding)
        result = run_check(CommitMessage.sanitize(raw), suggestions_filter: single_file_filter(path))
        application = apply_baseline(result, path)
        result = application.result if application
        findings = options[:commit_conventions] ? CommitMessage.conventions(raw) : []
        display_commit_message_result(result, path, application, findings)
        exit 1 if result.failed? || rule_findings_for(result).any? || findings.any?
      end

      def display_commit_message_result(result, path, application, findings)
        case options[:format]
        when "json"
          require "yeptris"
          payload = result_json_fields(result, path)
          payload["baseline"] = baseline_json_fields(application) if application
          if options[:commit_conventions]
            payload["conventions"] = findings.map { |f| CommitMessage::Finding.as_json(f) }
          end
          puts Yeptris::JSON.dump(payload, pretty: true)
        when "sarif"
          puts format_as_sarif(result, path, application: application)
        else
          text = format_as_text(result, path, application: application)
          if options[:commit_conventions]
            lines = [text, ""]
            if findings.empty?
              lines << "Commit message conventions: OK"
            else
              lines << "Commit message conventions:"
              findings.each do |finding|
                lines << "  line #{finding.line}: [#{finding.rule_id}] #{finding.message}"
              end
            end
            text = lines.join("\n")
          end
          puts text
        end
      end

      # ---- Explain helpers (issue #526) ----

      def read_explain_input(text)
        if text.nil?
          raise Errors::UsageError, "no text given (pass TEXT or pipe it on stdin)" if $stdin.tty?

          [$stdin.read, "<stdin>"]
        elsif File.file?(text)
          [File.read(text, encoding: Kotoshu.configuration.encoding), text]
        else
          [text, "<text>"]
        end
      end

      def explain_language
        raw = options[:language]
        raw = Kotoshu.configuration.default_language if raw.nil? || raw == "auto"
        code = raw.to_s.split("-").first.to_s.downcase
        code.empty? ? "en" : code
      end

      def explain_text(report, source)
        taxonomy = Kotoshu::Explain::Taxonomy
        lines = []
        lines << "Explain #{source}: #{report.edit_count} edit(s)"
        lines << format("Taxonomy v%s; grammar: %s; spelling: %s",
                        report.taxonomy_version,
                        report.sources["grammar"],
                        report.sources["spelling"] ? "on" : "off (dictionary not set up)")
        lines << ""
        lines << "Counts by class:"
        present = taxonomy::CLASSES.select { |klass| report.counts[klass].to_i.positive? }
        if present.empty?
          lines << "  (no edits found)"
        else
          present.each do |klass|
            lines << format("  %-15s %d", klass, report.counts[klass])
          end
        end
        unless report.edits.empty?
          lines << ""
          lines << "Edits:"
          report.edits.each_with_index do |edit, index|
            origin = if edit.rule_id
                       " (#{edit.rule_id})"
                     elsif edit.label
                       " (#{edit.label})"
                     else
                       ""
                     end
            lines << format("  %d. line %d [%s] %s -> %s%s",
                            index + 1, edit.line, edit.error_class,
                            edit.before.inspect, edit.after.inspect, origin)
          end
          lines << ""
          lines << "Class notes:"
          report.why.each do |klass, why|
            lines << "  #{klass}: #{why}"
          end
        end
        lines << ""
        lines << "Vocabulary (Kelly frequency tiers):"
        frequency = report.frequency
        if frequency.available
          band_counts = frequency.counts.map { |band, count| "#{band}=#{count}" }.join(" ")
          lines << "  bands: #{band_counts}"
          lines << "  document band: #{frequency.document_band || '(none)'}"
          if frequency.rarer_words.empty?
            lines << "  rarer than the rest of the text: (none)"
          else
            words = frequency.rarer_words.map { |entry| "#{entry.word} (#{entry.band}, #{entry.count})" }
            lines << "  rarer than the rest of the text: #{words.join(', ')}"
          end
        else
          lines << "  (frequency tiers not available for this language)"
        end
        lines << ""
        lines << "Note: classes come from model edit labels and rule IDs; they are a teaching aid, not a graded rubric."
        lines.join("\n")
      end

      # ---- Fix helpers (issue #527) ----

      def fix_target_files(targets)
        walker = DirectoryWalker.new
        files = []
        targets.each do |target|
          if File.file?(target)
            files << target
          else
            files.concat(walker.files(target))
          end
        end
        files.uniq
      end

      def fix_one_file(path, dry_run:)
        raw = File.read(path, encoding: Kotoshu.configuration.encoding)
        text = raw.scrub
        language = resolve_language(text)
        checker = Kotoshu.spellchecker_for(language)
        fixer = Kotoshu::Fixer.new(
          language: language, spellchecker: checker,
          threshold: options[:threshold].to_f, grammar: options[:grammar],
          model_dir: options[:model_dir], code: options[:code]
        )
        plan = fixer.plan(text)
        written = plan.changed? && !dry_run
        File.write(path, plan.fixed_text, encoding: Kotoshu.configuration.encoding) if written
        { path: path, plan: plan, text: text, written: written,
          diff: Kotoshu::Fixer.unified_diff(path, text, plan.fixed_text) }
      rescue Kotoshu::DictionaryNotFoundError => e
        raise Errors::ResourceUnavailable, e.message
      rescue Kotoshu::Grammar::Corrector::ModelUnavailable,
             Kotoshu::Models::OnnxModel::OnnxUnavailable, LoadError => e
        raise Errors::ResourceUnavailable, e.message
      end

      def fix_json_payload(results, dry_run:)
        {
          "dryRun" => dry_run,
          "files" => results.map do |result|
            plan = result[:plan]
            {
              "path" => result[:path],
              "changed" => plan.changed?,
              "written" => result[:written],
              "edits" => plan.edits.map { |edit| Kotoshu::Fixer::Edit.as_json(edit) },
              "skipped" => plan.skipped.map { |skip| Kotoshu::Fixer::Skipped.as_json(skip) },
              "diff" => result[:diff]
            }
          end,
          "appliedCount" => results.sum { |result| result[:plan].edits.size },
          "skippedCount" => results.sum { |result| result[:plan].skipped.size }
        }
      end

      def fix_text(results, dry_run:)
        if options[:diff]
          diffs = results.filter_map { |result| result[:diff].empty? ? nil : result[:diff].chomp }
          lines = diffs.empty? ? ["No fixes proposed"] : diffs
          lines << fix_summary(results, dry_run: true)
          return lines.join("\n")
        end

        lines = []
        results.each do |result|
          plan = result[:plan]
          next if plan.edits.empty? && plan.skipped.empty?

          lines << "#{result[:path]}: #{plan.edits.size} fix(es), #{plan.skipped.size} skipped"
          plan.edits.each do |edit|
            line = Documents::SourcePosition.line_for_offset(plan.text, edit.offset)
            lines << "  line #{line}: '#{edit.before}' -> '#{edit.after}' " \
                     "(#{edit.kind}, confidence #{format_confidence(edit.confidence)})"
          end
          plan.skipped.each do |skip|
            line = Documents::SourcePosition.line_for_offset(plan.text, skip.offset.to_i)
            confidence = skip.confidence ? ", confidence #{format_confidence(skip.confidence)}" : ""
            suggestion = skip.suggestion ? ", top '#{skip.suggestion}'" : ""
            lines << "  skipped line #{line}: '#{skip.before}' " \
                     "(#{skip.reason}#{confidence}#{suggestion})"
          end
        end
        lines << fix_summary(results, dry_run: dry_run)
        lines.join("\n")
      end

      def fix_summary(results, dry_run:)
        edits = results.sum { |result| result[:plan].edits.size }
        skipped = results.sum { |result| result[:plan].skipped.size }
        files = results.count { |result| result[:plan].changed? }
        noun = edits == 1 ? "fix" : "fixes"
        if dry_run
          "Dry run: #{edits} #{noun} proposed in #{files} file(s), #{skipped} skipped; no files written"
        else
          "Applied #{edits} #{noun} in #{files} file(s), #{skipped} skipped"
        end
      end

      def format_confidence(value)
        value.nil? ? "n/a" : format("%.2f", value)
      end

      # Single-file / stdin check (the pre-directory-mode behavior,
      # unchanged).
      def check_single_file(target)
        text, source = read_target(target)
        result = run_check(text, suggestions_filter: single_file_filter(source), source: source)
        application = apply_baseline(result, source)
        result = application.result if application
        display_result(result, source, application: application)
        failed = result.failed? || rule_findings_for(result).any?
        interactive_review(result, source) if options[:interactive] && failed
        exit 1 if failed
      end

      # Multi-target / directory check (plan 88).
      def check_targets(targets)
        targets.each do |target|
          raise Errors::UsageError, "File not found: #{target}" unless File.exist?(target)
        end

        runner = DirectoryCheck.new(
          targets,
          check: method(:run_check),
          baseline_path: options[:baseline],
          include_globs: Array(options[:include]),
          exclude_globs: Array(options[:exclude])
        )
        runner.run
        display_directory_result(runner)
        if options[:interactive]
          warn "# Interactive mode is file-only; skipping interactive review for directory targets"
        end
        exit 1 if runner.failed?
      end

      # Render the directory-mode result in the selected format.
      def display_directory_result(runner)
        case options[:format]
        when "json"
          puts directory_json(runner)
        when "sarif"
          puts directory_sarif(runner)
        else
          puts directory_text(runner)
        end
      end

      # Text output: one section per file (the same section the
      # single-file mode prints), plus a summary line.
      def directory_text(runner)
        if runner.file_count.zero?
          extensions = DirectoryWalker::TEXT_EXTENSIONS.join(" ")
          return "No text files found to check (known extensions: #{extensions})"
        end

        sections = runner.outcomes.map do |outcome|
          format_as_text(outcome.result, outcome.path, application: outcome.application)
        end
        file_noun = runner.file_count == 1 ? "file" : "files"
        error_noun = runner.error_count == 1 ? "error" : "errors"
        summary = "#{runner.file_count} #{file_noun} checked, " \
                  "#{runner.word_count} words, #{runner.error_count} #{error_noun}"
        rule_count = runner.rule_finding_count
        summary += ", #{rule_count} rule finding#{'s' unless rule_count == 1}" if rule_count.positive?
        sections << summary
        sections.join("\n\n")
      end

      # Combined JSON document: totals plus one entry per file.
      def directory_json(runner)
        require "yeptris"
        payload = {
          "success" => !runner.failed?,
          "fileCount" => runner.file_count,
          "wordCount" => runner.word_count,
          "errorCount" => runner.error_count,
          "suppressedCount" => runner.suppressed_count,
          "ruleFindingCount" => runner.rule_finding_count,
          "files" => runner.outcomes.map { |outcome| file_json(outcome) }
        }
        Yeptris::JSON.dump(payload, pretty: true)
      end

      # Per-file JSON entry: the single-file payload keys.
      def file_json(outcome)
        payload = result_json_fields(outcome.result, outcome.path)
        payload["baseline"] = baseline_json_fields(outcome.application) if outcome.application
        payload
      end

      # Combined SARIF document: one run per file (plan 88).
      def directory_sarif(runner)
        runs = runner.outcomes.map do |outcome|
          sarif_run(outcome.result, outcome.path,
                    application: outcome.application,
                    include_suppressed: options[:show_suppressed])
        end
        Yeptris::JSON.dump(sarif_document(runs), pretty: true)
      end
    end
  end
end
