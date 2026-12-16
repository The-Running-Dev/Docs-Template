<#
.SYNOPSIS
    Pester tests for scripts/template/Test-Documentation.ps1 — the documentation gate.

.DESCRIPTION
    Drives the real gate against fixtures under TestDrive:, the same way
    SetupDocs.Tests.ps1 drives the installer, rather than unit-testing its
    internal functions. The gate refuses a link that resolves outside the
    repository root, and it finds that root from its own location, so the
    tests run a copy of it inside a fixture repository under TestDrive: (a
    '.git' folder is the marker). Every fixture lives in that repository, and
    a file placed beside it is outside, which the confinement cases need.
    -SettingsPath is a parameter, so no installed rules file is needed.

    The gate throws on a blocking finding, so each invocation catches that and
    folds it into the captured output alongside anything written before it.

    Focused on link extraction, and asserting both directions: a broken target
    must be reported, and a valid one must not be. A target the extractor
    cannot parse is skipped silently rather than reported — a check that
    quietly stops checking looks identical to one that passes, which is the
    failure mode these exist to catch.

    Requires Pester 5+.
#>

BeforeAll {
    $script:repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
    $script:fixtureRoot = Join-Path $TestDrive 'repo'
    New-Item -ItemType Directory -Path (Join-Path $script:fixtureRoot '.git') -Force | Out-Null
    $gateCopy = Join-Path $script:fixtureRoot 'scripts'
    New-Item -ItemType Directory -Path $gateCopy -Force | Out-Null
    Copy-Item -LiteralPath (Join-Path $repoRoot 'scripts' 'template' 'Test-Documentation.ps1') -Destination $gateCopy
    $script:gateScript = Join-Path $gateCopy 'Test-Documentation.ps1'

    # No GeneratedFiles and no terminology, so a fixture exercises link
    # resolution alone and nothing else can colour the result.
    $script:rulesPath = Join-Path $TestDrive 'MinimalRules.psd1'
    Set-Content -LiteralPath $script:rulesPath -NoNewline -Value @'
@{
    Terminology = @()
    ExcludedSegments = @('.git')
    GeneratedFiles = @()
    ExcludedFiles = @()
}
'@

    function New-GateFixture {
        param(
            [Parameter(Mandatory)][string] $Name,
            [Parameter(Mandatory)][string] $Markdown,
            [string[]] $AlsoCreate = @()
        )

        $dir = Join-Path $script:fixtureRoot $Name
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $dir 'index.md') -Value $Markdown -NoNewline
        foreach ($file in $AlsoCreate) {
            $path = Join-Path $dir $file
            $parent = Split-Path -Parent $path
            if ($parent) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
            Set-Content -LiteralPath $path -Value "# Target" -NoNewline
        }
        return $dir
    }

    function Invoke-Gate {
        param([Parameter(Mandatory)][string] $FixtureDir)

        # The inner catch turns the gate's terminating error into an output
        # object, so findings written before it are not lost with it.
        return & {
            try { & $script:gateScript -Path $FixtureDir -SettingsPath $script:rulesPath }
            catch { $_ }
        } *>&1 | Out-String
    }
}

Describe 'Test-Documentation.ps1 link extraction' {
    It 'reports a broken relative link' {
        $dir = New-GateFixture -Name 'broken-plain' -Markdown @'
# Doc

See [the target](./missing.md).
'@
        Invoke-Gate -FixtureDir $dir | Should -Match 'missing\.md'
    }

    It 'accepts a relative link whose target exists' {
        $dir = New-GateFixture -Name 'valid-plain' -AlsoCreate @('target.md') -Markdown @'
# Doc

See [the target](./target.md).
'@
        Invoke-Gate -FixtureDir $dir | Should -Not -Match 'does not exist'
    }

    It 'sees an angle-bracket destination containing a space' {
        # A single [^)\s]+ class cannot match across the space, so this link was
        # skipped entirely -- never checked rather than reported.
        $dir = New-GateFixture -Name 'angle-space-broken' -Markdown @'
# Doc

See [the target](<./some missing file.md>).
'@
        Invoke-Gate -FixtureDir $dir | Should -Match 'some missing file\.md'
    }

    It 'accepts an angle-bracket destination whose target exists' {
        $dir = New-GateFixture -Name 'angle-space-valid' -AlsoCreate @('some file.md') -Markdown @'
# Doc

See [the target](<./some file.md>).
'@
        Invoke-Gate -FixtureDir $dir | Should -Not -Match 'does not exist'
    }

    It 'does not truncate a bare destination at a balanced parenthesis' {
        # './foo(bar).md' was captured as './foo(bar' and reported broken even
        # with the real file present, so this asserts the false positive is gone
        # rather than merely that something was reported.
        $dir = New-GateFixture -Name 'balanced-parens' -AlsoCreate @('foo(bar).md') -Markdown @'
# Doc

See [the target](./foo(bar).md).
'@
        Invoke-Gate -FixtureDir $dir | Should -Not -Match 'does not exist'
    }

    It 'sees a destination with nested balanced parentheses' {
        # '\([^()]*\)' consumed one level only, so '((deep))' failed to match and
        # the link was skipped -- never checked rather than reported, the same
        # class of miss the angle-bracket case had.
        $dir = New-GateFixture -Name 'nested-parens-broken' -Markdown @'
# Doc

See [the target](./missing((deep)).md).
'@
        Invoke-Gate -FixtureDir $dir | Should -Match 'missing\(\(deep\)\)\.md'
    }

    It 'accepts a nested-parenthesis destination whose target exists' {
        $dir = New-GateFixture -Name 'nested-parens-valid' -AlsoCreate @('foo((bar)).md') -Markdown @'
# Doc

See [the target](./foo((bar)).md).
'@
        Invoke-Gate -FixtureDir $dir | Should -Not -Match 'does not exist'
    }

    It 'does not treat an unbalanced destination as a link' {
        # A stray '(' leaves the scanner mid-nesting at end of line. Reporting a
        # partial capture would invent a finding the document does not contain,
        # so the link is skipped rather than guessed at.
        $dir = New-GateFixture -Name 'unbalanced-parens' -Markdown @'
# Doc

See [the target](./broken(unclosed.md).
'@
        Invoke-Gate -FixtureDir $dir | Should -Not -Match 'does not exist'
    }
}

Describe 'Test-Documentation.ps1 heading anchors' {
    It 'keeps inline code in a heading slug' {
        # Headings were read from the masked lines, so the code span was blanked
        # and '#target-vm-windows11-test-runtime' was reported missing even though
        # Docusaurus generates exactly that anchor.
        $dir = New-GateFixture -Name 'inline-code-heading' -Markdown @'
# Doc

See [the VM](#target-vm-windows11-test-runtime).

## Target VM: `Windows11-Test` [runtime]
'@
        Invoke-Gate -FixtureDir $dir | Should -Not -Match 'target-vm-windows11-test-runtime'
    }

    It 'still ignores a heading inside a fenced code block' {
        $dir = New-GateFixture -Name 'fenced-heading' -Markdown @'
# Doc

See [the section](#not-a-heading).

```md
## Not a heading
```
'@
        Invoke-Gate -FixtureDir $dir | Should -Match 'not-a-heading'
    }
}

Describe 'Test-Documentation.ps1 inline anchors' {
    It 'accepts a link to an inline anchor tag' {
        $dir = New-GateFixture -Name 'inline-anchor' -Markdown @'
# Doc

See [the retired row](#w114).

| Slice | Status |
| --- | --- |
| <a id="w114"></a>W114 | retired |
'@
        Invoke-Gate -FixtureDir $dir | Should -Not -Match 'w114'
    }

    It 'ignores an anchor tag inside a fenced code block' {
        $dir = New-GateFixture -Name 'fenced-inline-anchor' -Markdown @'
# Doc

See [the example](#only-in-code).

```html
<a id="only-in-code"></a>
```
'@
        Invoke-Gate -FixtureDir $dir | Should -Match 'only-in-code'
    }
}

Describe 'Test-Documentation.ps1 terminology' {
    BeforeAll {
        $script:termRules = Join-Path $TestDrive 'TerminologyRules.psd1'
        Set-Content -LiteralPath $script:termRules -NoNewline -Value @'
@{
    Terminology = @(
        @{ Required = 'GitHub'; Variants = @('Github', 'Git Hub') }
        @{ Required = 'Dockerfile'; Variants = @('Docker', 'Docker file') }
        @{ Required = 'npm'; Variants = @('NPM') }
    )
    ExcludedSegments = @('.git')
    GeneratedFiles = @()
    ExcludedFiles = @()
}
'@

        function Invoke-TermGate {
            param([Parameter(Mandatory)][string] $FixtureDir)

            return & {
                try { & $script:gateScript -Path $FixtureDir -SettingsPath $script:termRules }
                catch { $_ }
            } *>&1 | Out-String
        }
    }

    It 'reports a wrong spelling with its line, column and required form' {
        $dir = New-GateFixture -Name 'term-basic' -Markdown "# Doc`n`nHosted on Github today.`n"
        Invoke-TermGate -FixtureDir $dir | Should -Match "index\.md:3:11 \[Warning\] Terminology: Use 'GitHub' instead of 'Github'"
    }

    It 'matches whole words only, and case-sensitively' {
        $dir = New-GateFixture -Name 'term-whole-word' -Markdown "# Doc`n`nGithubber and my-Github and github are fine.`n"
        Invoke-TermGate -FixtureDir $dir | Should -Not -Match 'Terminology'
    }

    It 'prefers the longest variant where one is a prefix of another' {
        $dir = New-GateFixture -Name 'term-longest' -Markdown "# Doc`n`nUse a Docker file here.`n"
        $output = Invoke-TermGate -FixtureDir $dir
        $output | Should -Match "instead of 'Docker file'"
        $output | Should -Not -Match "instead of 'Docker'\."
    }

    It 'reports every occurrence on a line' {
        $dir = New-GateFixture -Name 'term-repeat' -Markdown "# Doc`n`nNPM or NPM.`n"
        ([regex]::Matches((Invoke-TermGate -FixtureDir $dir), "instead of 'NPM'")).Count | Should -Be 2
    }

    It 'ignores code spans, fences and link targets' {
        $dir = New-GateFixture -Name 'term-masked' -Markdown @'
# Doc

Run `NPM install`, or see [the site](https://example.com/Github/NPM).

```sh
NPM install
```
'@
        Invoke-TermGate -FixtureDir $dir | Should -Not -Match 'Terminology'
    }
}

Describe 'Test-Documentation.ps1 claims' {
    BeforeAll {
        # Each case names its fixture folder, so Owners and Scope point at <name>/index.md
        # and <name>/other.md, the paths the gate computes relative to the root.
        function Invoke-ClaimGate {
            param(
                [Parameter(Mandatory)][string] $Name,
                [Parameter(Mandatory)][string] $Index,
                [string] $Other
            )

            $dir = New-GateFixture -Name $Name -Markdown $Index
            if ($Other) { Set-Content -LiteralPath (Join-Path $dir 'other.md') -Value $Other -NoNewline }
            $rules = Join-Path $TestDrive "$Name-rules.psd1"
            Set-Content -LiteralPath $rules -NoNewline -Value @"
@{
    Terminology = @()
    ExcludedSegments = @('.git')
    GeneratedFiles = @()
    ExcludedFiles = @()
    Claims = @{
        Owners = @{ 'consumer-architecture' = '$Name/index.md' }
        Scope = @('$Name/index.md', '$Name/other.md')
        EvidenceTokens = @(
            @{ Token = 'ArchitectureTest'; MaxStrength = 'contract-checked' }
            @{ Token = 'SmokeTest'; MaxStrength = 'executed' }
        )
    }
}
"@
            return & {
                try { & $script:gateScript -Path $dir -SettingsPath $rules }
                catch { $_ }
            } *>&1 | Out-String
        }

        function New-Claim([string] $Strength, [string] $Evidence) {
            $text = "<!-- claim:consumer-architecture`nstrength: $Strength`n"
            if ($Evidence) { $text += "evidence: $Evidence`n" }
            return $text + '-->'
        }
    }

    It 'passes a claim in its owner file with sufficient evidence' {
        $out = Invoke-ClaimGate -Name 'claim-ok' -Index ("# Doc`n`n" + (New-Claim 'contract-checked' 'ArchitectureTest') + "`n")
        $out | Should -Not -Match 'Claim'
        $out | Should -Match 'Documentation checks passed'
    }

    It 'rejects a claim declared outside its owner file' {
        $out = Invoke-ClaimGate -Name 'claim-misplaced' -Index "# Doc`n" -Other ("# Other`n`n" + (New-Claim 'contract-checked' 'ArchitectureTest'))
        $out | Should -Match 'ClaimDuplicateOwner'
    }

    It 'rejects a claim declared twice in its owner file' {
        $block = New-Claim 'contract-checked' 'ArchitectureTest'
        $out = Invoke-ClaimGate -Name 'claim-twice' -Index "# Doc`n`n$block`n`n$block`n"
        $out | Should -Match 'ClaimDuplicateOwner'
    }

    It 'rejects an unknown strength' {
        $out = Invoke-ClaimGate -Name 'claim-strength' -Index ("# Doc`n`n" + (New-Claim 'solid' 'ArchitectureTest') + "`n")
        $out | Should -Match "ClaimInvalidStrength.*'solid'"
    }

    It 'rejects a strength above unvalidated that cites no evidence' {
        $out = Invoke-ClaimGate -Name 'claim-no-evidence' -Index ("# Doc`n`n" + (New-Claim 'executed' '') + "`n")
        $out | Should -Match 'ClaimMissingEvidence'
    }

    It 'rejects evidence that cannot support the claimed strength' {
        $out = Invoke-ClaimGate -Name 'claim-weak' -Index ("# Doc`n`n" + (New-Claim 'executed' 'ArchitectureTest') + "`n")
        $out | Should -Match 'ClaimInsufficientEvidence'
    }

    It 'accepts the strongest of several cited gates' {
        $out = Invoke-ClaimGate -Name 'claim-strong' -Index ("# Doc`n`n" + (New-Claim 'executed' 'ArchitectureTest, SmokeTest') + "`n")
        $out | Should -Not -Match 'Claim'
    }

    It 'flags a strength restated in a document that owns no claim' {
        $out = Invoke-ClaimGate -Name 'claim-restated' -Index ("# Doc`n`n" + (New-Claim 'unvalidated' '') + "`n") -Other "# Other`n`nARM64 support remains unvalidated.`n"
        $out | Should -Match 'ClaimRestatement'
    }

    It 'does not flag a restatement inside code' {
        $out = Invoke-ClaimGate -Name 'claim-restated-code' -Index ("# Doc`n`n" + (New-Claim 'unvalidated' '') + "`n") -Other "# Other`n`nSupport ``remains unvalidated`` here.`n"
        $out | Should -Not -Match 'ClaimRestatement'
    }

    It 'flags a coverage floor presented as a proven claim' {
        $out = Invoke-ClaimGate -Name 'floor-bad' -Index "# Doc`n`nThe coverage floor proves the library works.`n"
        $out | Should -Match 'CoverageFloorScope'
    }

    It 'accepts a coverage floor that states it is a lower bound' {
        $out = Invoke-ClaimGate -Name 'floor-ok' -Index "# Doc`n`nThe coverage floor is a unit-only lower bound, not proof the library is tested.`n"
        $out | Should -Not -Match 'CoverageFloorScope'
    }

    It 'checks nothing when the rules declare no Claims' {
        $dir = New-GateFixture -Name 'claim-none' -Markdown ("# Doc`n`n<!-- claim:x`nstrength: bogus`n-->`n`nThe coverage floor proves it.`n")
        Invoke-Gate -FixtureDir $dir | Should -Not -Match 'Claim|CoverageFloor'
    }
}

Describe 'Test-Documentation.ps1 size budgets and extensions' {
    BeforeAll {
        # A fixture with its own rules file carrying extra keys, and optional extra files
        # written relative to the fixture repository root.
        function Invoke-RulesGate {
            param(
                [Parameter(Mandatory)][string] $Name,
                [Parameter(Mandatory)][string] $Index,
                [Parameter(Mandatory)][AllowEmptyString()][string] $ExtraRules,
                [hashtable] $RootFile = @{}
            )

            $dir = New-GateFixture -Name $Name -Markdown $Index
            foreach ($relative in $RootFile.Keys) {
                $path = Join-Path $script:fixtureRoot $relative
                New-Item -ItemType Directory -Path (Split-Path -Parent $path) -Force | Out-Null
                Set-Content -LiteralPath $path -Value $RootFile[$relative] -NoNewline
            }
            $rules = Join-Path $TestDrive "$Name-rules.psd1"
            Set-Content -LiteralPath $rules -NoNewline -Value @"
@{
    Terminology = @()
    ExcludedSegments = @('.git')
    GeneratedFiles = @()
    ExcludedFiles = @()
$ExtraRules
}
"@
            return & {
                try { & $script:gateScript -Path $dir -SettingsPath $rules }
                catch { $_ }
            } *>&1 | Out-String
        }
    }

    It 'reports a file over its byte budget' {
        $out = Invoke-RulesGate -Name 'budget-over' -Index ('# Doc ' + ('x' * 200)) -ExtraRules @"
    SizeBudgets = @( @{ Path = 'budget-over/*.md'; Bytes = 100 } )
"@
        $out | Should -Match 'budget-over/index\.md:1:1 \[Error\] SizeBudget: File is \d+ bytes, over the 100-byte budget'
        $out | Should -Match 'Documentation checks failed'
    }

    It 'passes a file within its byte budget' {
        $out = Invoke-RulesGate -Name 'budget-under' -Index '# Doc' -ExtraRules @"
    SizeBudgets = @( @{ Path = 'budget-under/*.md'; Bytes = 100 } )
"@
        $out | Should -Match 'Documentation checks passed'
        $out | Should -Not -Match 'SizeBudget'
    }

    It 'honours the Warning severity of a budget' {
        $out = Invoke-RulesGate -Name 'budget-warn' -Index ('# Doc ' + ('x' * 200)) -ExtraRules @"
    SizeBudgets = @( @{ Path = 'budget-warn/*.md'; Bytes = 100; Severity = 'Warning' } )
"@
        $out | Should -Match '\[Warning\] SizeBudget'
        $out | Should -Match 'Documentation checks passed'
    }

    It 'skips a file with a reasoned exemption' {
        $out = Invoke-RulesGate -Name 'budget-exempt' -Index ('# Doc ' + ('x' * 200)) -ExtraRules @"
    SizeBudgets = @( @{
        Path = 'budget-exempt/*.md'; Bytes = 100
        Exemptions = @( @{ Path = 'budget-exempt/index.md'; Reason = 'A ledger searched by identifier.' } )
    } )
"@
        $out | Should -Match 'Documentation checks passed'
    }

    It 'fails an exemption that gives no reason' {
        $out = Invoke-RulesGate -Name 'budget-noreason' -Index ('# Doc ' + ('x' * 200)) -ExtraRules @"
    SizeBudgets = @( @{
        Path = 'budget-noreason/*.md'; Bytes = 100
        Exemptions = @( @{ Path = 'budget-noreason/index.md' } )
    } )
"@
        $out | Should -Match "Exemption 'budget-noreason/index\.md' from the 'budget-noreason/\*\.md' budget has no Reason"
    }

    It 'does not let a single star cross directories' {
        $dir = New-GateFixture -Name 'budget-glob' -Markdown '# Doc' -AlsoCreate @('deep/inner.md')
        Set-Content -LiteralPath (Join-Path $dir 'deep' 'inner.md') -NoNewline -Value ('# Inner ' + ('x' * 200))
        $rules = Join-Path $TestDrive 'budget-glob-rules.psd1'
        Set-Content -LiteralPath $rules -NoNewline -Value @'
@{
    Terminology = @()
    ExcludedSegments = @('.git')
    GeneratedFiles = @()
    ExcludedFiles = @()
    SizeBudgets = @( @{ Path = 'budget-glob/*.md'; Bytes = 100 } )
}
'@
        $out = & { try { & $script:gateScript -Path $dir -SettingsPath $rules } catch { $_ } } *>&1 | Out-String
        $out | Should -Match 'Documentation checks passed'
    }

    It 'runs an extension and reports the findings it emits' {
        $extension = @'
param([Parameter(Mandatory)][hashtable] $Context)
foreach ($file in $Context.File) {
    New-DocumentationFinding -RelativePath (Get-RelativeDocumentationPath -FullPath $file.FullName -Root $Context.Root) `
        -Line 1 -Column 1 -Severity 'Error' -Rule 'ProjectRule' -Message "Seen $($Context.MaskedLine[$file.FullName].Count) line(s)."
}
'@
        $out = Invoke-RulesGate -Name 'ext-finding' -Index '# Doc' -ExtraRules "    Extensions = @('ext-finding-checks/Check.ps1')" -RootFile @{ 'ext-finding-checks/Check.ps1' = $extension }
        $out | Should -Match 'ext-finding/index\.md:1:1 \[Error\] ProjectRule: Seen 1 line\(s\)\.'
    }

    It 'passes when an extension emits nothing' {
        $out = Invoke-RulesGate -Name 'ext-clean' -Index '# Doc' -ExtraRules "    Extensions = @('ext-clean-checks/Check.ps1')" -RootFile @{ 'ext-clean-checks/Check.ps1' = 'param([hashtable] $Context)' }
        $out | Should -Match 'Documentation checks passed'
    }

    It 'fails a missing extension' {
        $out = Invoke-RulesGate -Name 'ext-missing' -Index '# Doc' -ExtraRules "    Extensions = @('ext-missing-checks/Nope.ps1')"
        $out | Should -Match "\[Error\] Extension: Extension 'ext-missing-checks/Nope\.ps1' does not exist"
    }

    It 'refuses an extension outside the repository root' {
        $out = Invoke-RulesGate -Name 'ext-outside' -Index '# Doc' -ExtraRules "    Extensions = @('../outside.ps1')"
        $out | Should -Match "\[Error\] Extension: Extension '\.\./outside\.ps1' resolves outside the repository root"
    }

    It 'reports an extension that throws' {
        $out = Invoke-RulesGate -Name 'ext-throws' -Index '# Doc' -ExtraRules "    Extensions = @('ext-throws-checks/Check.ps1')" -RootFile @{ 'ext-throws-checks/Check.ps1' = "param([hashtable] `$Context)`nthrow 'boom'" }
        $out | Should -Match '\[Error\] Extension: Extension failed: boom'
    }

    It 'reports extension output that is not a finding' {
        $out = Invoke-RulesGate -Name 'ext-junk' -Index '# Doc' -ExtraRules "    Extensions = @('ext-junk-checks/Check.ps1')" -RootFile @{ 'ext-junk-checks/Check.ps1' = "param([hashtable] `$Context)`n'not a finding'" }
        $out | Should -Match '\[Error\] Extension: Extension emitted output that is not a finding'
    }

    It 'runs no extension when the key is absent' {
        $out = Invoke-RulesGate -Name 'ext-none' -Index '# Doc' -ExtraRules ''
        $out | Should -Match 'Documentation checks passed'
    }
}

Describe 'Test-Documentation.ps1 repository root confinement' {
    BeforeAll {
        # Real files just outside the fixture repository: a target that does not
        # exist would be reported anyway, so these prove the refusal is about
        # where the link points rather than whether it resolves.
        Set-Content -LiteralPath (Join-Path $TestDrive 'outside.md') -Value '# Outside' -NoNewline
        New-Item -ItemType Directory -Path (Join-Path $TestDrive 'repo-other') -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $TestDrive 'repo-other' 'x.md') -Value '# Sibling' -NoNewline
    }

    It 'refuses an existing target above the repository root' {
        $dir = New-GateFixture -Name 'escape-existing' -Markdown @'
# Doc

See [outside](../../outside.md).
'@
        Invoke-Gate -FixtureDir $dir | Should -Match 'outside\.md'' resolves outside the repository root'
    }

    It 'refuses a sibling folder whose name starts with the root''s name' {
        # A string-prefix comparison would take '<root>-other' as inside.
        $dir = New-GateFixture -Name 'escape-sibling' -Markdown @'
# Doc

See [sibling](../../repo-other/x.md).
'@
        Invoke-Gate -FixtureDir $dir | Should -Match 'resolves outside the repository root'
    }

    It 'refuses a percent-encoded climb after decoding it' {
        $dir = New-GateFixture -Name 'escape-encoded' -Markdown @'
# Doc

See [encoded](..%2F..%2Foutside.md).
'@
        Invoke-Gate -FixtureDir $dir | Should -Match 'resolves outside the repository root'
    }

    It 'accepts a link that leaves and re-enters the repository root' {
        $dir = New-GateFixture -Name 'escape-reenter' -AlsoCreate @('target.md') -Markdown @'
# Doc

See [it](../../repo/escape-reenter/target.md).
'@
        $output = Invoke-Gate -FixtureDir $dir
        $output | Should -Not -Match 'resolves outside'
        $output | Should -Match 'Documentation checks passed'
    }
}
