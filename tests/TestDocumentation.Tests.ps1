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
