@{
    # Product and technology names whose casing must stay consistent across
    # authored documentation. Each Required spelling lists the incorrect
    # variants to reject. Matching is case-sensitive and whole-word, and runs
    # only over prose: fenced code, inline code, link targets, and bare URLs are
    # masked before these rules apply, so `npm install`, ```powershell fences,
    # and github.com URLs are never flagged.
    #
    # These are the names most projects share. Add your own product name and its
    # common misspellings; that is usually the rule that earns its keep.
    Terminology = @(
        @{ Required = 'GitHub'; Variants = @('Github', 'GitHUB', 'Git Hub') }
        @{ Required = 'GitLab'; Variants = @('Gitlab', 'Git Lab') }
        @{ Required = 'PowerShell'; Variants = @('Powershell', 'Power Shell') }
        @{ Required = 'JavaScript'; Variants = @('Javascript', 'Java Script') }
        @{ Required = 'TypeScript'; Variants = @('Typescript', 'Type Script') }
        @{ Required = 'Node.js'; Variants = @('NodeJS', 'Nodejs', 'node js') }
        @{ Required = 'npm'; Variants = @('NPM', 'Npm') }
        @{ Required = 'Docusaurus'; Variants = @('DocuSaurus', 'docusaurus') }
        @{ Required = 'Dockerfile'; Variants = @('DockerFile', 'docker file', 'Docker file') }
        @{ Required = 'Docker Compose'; Variants = @('docker compose', 'Docker-Compose') }
        @{ Required = 'macOS'; Variants = @('MacOS', 'Mac OS', 'macos', 'OSX') }
        @{ Required = 'JSON'; Variants = @('Json') }
        @{ Required = 'YAML'; Variants = @('Yaml', 'yaml file') }
    )

    # Path segments never scanned. Generated, vendored, and dependency trees are
    # not authored here.
    ExcludedSegments = @(
        '.git'
        'artifacts'
        'build'
        'coverage'
        'dist'
        'node_modules'
    )

    # --- GeneratedFiles:start ---
    # Files generated from another file, checked for drift rather than scanned.
    # Each entry names the generated file, its source, and the script that
    # produces the expected content, all relative to the project root. The
    # generator and this check share that script so they cannot disagree.
    #
    # Set SiteUrl to the published origin, with a trailing slash, so absolute
    # links in the README resolve to site-relative links on the homepage.
    #
    # Path here follows Arguments.RouteBasePath: 'docs/docs/index.md' when it
    # is '/' (the README becomes the docs index), or 'docs/src/pages/index.md'
    # for any other value (the README becomes the site root instead, since
    # nothing else routes '/' at a non-root routeBasePath). setup-docs.ps1
    # substitutes both together from the same value, so they cannot disagree.
    #
    # The start/end markers above and below are load-bearing: setup-docs.ps1
    # locates this exact block by those two comment lines to remove it entirely
    # when -NoHomepage is passed. Keep them if you edit this block by hand.
    GeneratedFiles = @(
        @{
            Path = 'docs/docs/index.md'
            Source = 'README.md'
            Generator = 'build/ConvertTo-DocumentationHomepage.ps1'
            SourceParameter = 'ReadmePath'
            Arguments = @{
                Title = 'Home'
                Description = ''
                SiteUrl = ''
                RouteBasePath = '/'
            }
        }
    )
    # --- GeneratedFiles:end ---

    # Optional. A project that states how well each capability is validated can have
    # the gate enforce one canonical owner per subject, a valid strength, and evidence
    # sufficient for that strength. Omit the key to skip these checks entirely.
    #
    # A claim is an HTML comment in its owner file, invisible when rendered:
    #
    #   <!-- claim:consumer-architecture
    #   strength: contract-checked
    #   evidence: ArchitectureTest
    #   -->
    #
    # Owners maps each subject to the one file allowed to declare it. Scope lists the
    # documents checked, which also bounds the coverage-floor rule: a line there that
    # mentions the coverage floor with a proven/tested/verified claim must also say it
    # is a unit-only lower bound. EvidenceTokens ranks each citable gate by the highest
    # strength it can support (unvalidated < contract-checked < executed).
    #
    # Claims = @{
    #     Owners = @{ 'consumer-architecture' = 'README.md' }
    #     Scope = @('README.md')
    #     EvidenceTokens = @(
    #         @{ Token = 'ArchitectureTest'; MaxStrength = 'contract-checked' }
    #         @{ Token = 'PackedConsumerSmokeTest'; MaxStrength = 'executed' }
    #     )
    # }

    # Optional. Byte budgets for the Markdown files a glob names, for files that are read
    # whole by a person or an agent. A file over its budget is a finding at the stated
    # Severity ('Error' blocks, 'Warning' does not), naming the file and its size. `**`
    # crosses directories; `*` does not. An exemption names one file and must carry a
    # Reason: the gate fails on an exemption without one, so a new exemption is a reviewed
    # statement and never a silent skip. Omit the key to skip these checks entirely.
    #
    # SizeBudgets = @(
    #     @{
    #         Path = 'docs/docs/**/*.md'
    #         Bytes = 65536
    #         Severity = 'Error'
    #         Exemptions = @(
    #             @{ Path = 'docs/docs/TODO.md'; Reason = 'A ledger searched by identifier, not read through.' }
    #         )
    #     }
    # )

    # Optional. Project scripts, relative to the project root, that add checks specific to
    # this project: rules about its own generated files, registers or layout. Each runs as
    # `& <script> -Context <hashtable>` and emits findings built with
    # New-DocumentationFinding, which it can call because it runs as a child of the gate.
    # The context holds Root, File (the scanned files), Settings, SettingsPath, AnchorCache
    # and MaskedLine (masked lines per file full path). A script that is missing, resolves
    # outside the repository, throws, or emits something that is not a finding is itself
    # an Error finding. Omit the key to run none.
    #
    # Extensions = @('build/Test-ProjectDocumentation.ps1')

    # Individual files excluded from scanning, relative to the project root.
    ExcludedFiles = @(
        'CHANGELOG.md'
    )
}
