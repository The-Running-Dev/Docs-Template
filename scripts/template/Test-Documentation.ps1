<#
.SYNOPSIS
Runs the repository Markdown link and terminology gate.

.DESCRIPTION
Validates authored Markdown that the documentation site build never sees.

Docusaurus already fails on unresolved links inside docs/, so this gate covers
the rest: root Markdown such as README.md and TODO.md, and cross-file relative
links and heading anchors everywhere.

Relative link targets must exist on disk, and a #fragment must match a heading
in the target document. External and site-absolute links are reported as out of
scope rather than fetched, so the gate never depends on network reachability.

Terminology rules enforce consistent product-name casing over prose only.
Fenced code, inline code, link targets, and bare URLs are masked first, so
commands, file paths, and URLs are never flagged.

.PARAMETER Path
One or more files or directories to scan. Defaults to the repository root.

.PARAMETER SettingsPath
Rules file to apply. Defaults to .config/DocumentationRules.psd1.

.PARAMETER TreatWarningsAsErrors
Fail the gate on any finding, including 'Warning' severity (currently
Terminology only). Without this switch, only 'Error' findings fail the gate;
warnings are printed but do not block.
#>
[CmdletBinding()]
param (
    [Parameter()]
    [ValidateNotNullOrEmpty()]
    [string[]] $Path,

    [Parameter()]
    [ValidateNotNullOrEmpty()]
    [string] $SettingsPath,

    [Parameter()]
    [switch] $TreatWarningsAsErrors
)

Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'

function Find-DocumentationRepositoryRoot {
    <#
    .SYNOPSIS
    Walks upward from a starting path to the nearest directory containing
    '.git', which may be a directory (a normal clone) or a file (a submodule
    or worktree). Not '..' from the script: this script can be installed at
    any depth via -ScriptDir, so the root cannot be assumed to be one level up.
    #>
    param (
        [Parameter(Mandatory)]
        [string] $StartPath
    )

    $current = [IO.Path]::GetFullPath($StartPath)
    while ($true) {
        if (Test-Path -LiteralPath (Join-Path $current '.git')) {
            return $current
        }

        $parent = Split-Path -Parent $current
        if ([string]::IsNullOrEmpty($parent) -or $parent -eq $current) {
            throw [System.IO.DirectoryNotFoundException]::new(
                "Could not locate the repository root above '$StartPath': " +
                "no '.git' was found in any parent directory."
            )
        }
        $current = $parent
    }
}

# Normally this script lives inside the project it checks, so its own location
# finds the root. It can also run from outside one -- the published image exposes
# it as Invoke-DocsTest from /PSModule/Scripts, where no '.git' exists above it --
# so fall back to the working directory, which is the mounted project. The script
# location is tried first so a consumer's installed copy keeps resolving to its
# own repository even when invoked from elsewhere.
$repositoryRoot = $null
foreach ($start in @($PSScriptRoot, (Get-Location).Path)) {
    if ([string]::IsNullOrWhiteSpace($start)) { continue }
    try {
        $repositoryRoot = Find-DocumentationRepositoryRoot -StartPath $start
        break
    }
    catch [System.IO.DirectoryNotFoundException] {
        continue
    }
}

if (-not $repositoryRoot) {
    throw [System.IO.DirectoryNotFoundException]::new(
        "Could not locate the repository root from '$PSScriptRoot' or " +
        "'$((Get-Location).Path)': no '.git' was found in any parent directory."
    )
}

if (-not $PSBoundParameters.ContainsKey('SettingsPath')) {
    $SettingsPath = Join-Path $repositoryRoot '.config' 'DocumentationRules.psd1'
}

if (-not (Test-Path -LiteralPath $SettingsPath -PathType Leaf)) {
    throw [System.IO.FileNotFoundException]::new(
        "Documentation rules file not found: '$SettingsPath'."
    )
}

$settings = Import-PowerShellDataFile -LiteralPath $SettingsPath

# Terminology is checked on every prose line, so one compiled alternation
# replaces a regex per variant per line. It keeps the same whole-word rule and
# maps each match back to the spelling it requires. Longer variants come first,
# so 'Docker file' wins over a shorter variant that is its prefix.
$terminologyByVariant = [System.Collections.Generic.Dictionary[string, string]]::new(
    [System.StringComparer]::Ordinal
)
foreach ($rule in $settings.Terminology) {
    foreach ($variant in $rule.Variants) {
        if (-not $terminologyByVariant.ContainsKey($variant)) {
            $terminologyByVariant[$variant] = $rule.Required
        }
    }
}
$terminologyMatcher = if ($terminologyByVariant.Count -gt 0) {
    $alternatives = @(
        $terminologyByVariant.Keys |
            Sort-Object -Property Length -Descending |
            ForEach-Object { [regex]::Escape($_) }
    )
    [regex]::new(
        '(?<![\w-])(?<variant>' + ($alternatives -join '|') + ')(?![\w-])',
        [Text.RegularExpressions.RegexOptions]::CultureInvariant
    )
}

if (-not $PSBoundParameters.ContainsKey('Path')) {
    $Path = @($repositoryRoot)
}

function Get-RelativeDocumentationPath {
    param (
        [Parameter(Mandatory)]
        [string] $FullPath,

        [Parameter(Mandatory)]
        [string] $Root
    )

    return [IO.Path]::GetRelativePath($Root, $FullPath).Replace('\', '/')
}

function Test-ExcludedDocumentationPath {
    param (
        [Parameter(Mandatory)]
        [string] $RelativePath,

        [Parameter(Mandatory)]
        [hashtable] $Settings
    )

    $segments = $RelativePath.Split('/')
    foreach ($segment in $Settings.ExcludedSegments) {
        if ($segments -contains $segment) {
            return $true
        }
    }

    foreach ($excluded in $Settings.ExcludedFiles) {
        if ($RelativePath -eq $excluded -or $RelativePath.StartsWith("$excluded/")) {
            return $true
        }
    }

    return $false
}

function Get-MarkdownFileWithoutExcludedSegment {
    <#
    .SYNOPSIS
    Recurses a directory for *.md files, pruning excluded segments as it goes.

    .DESCRIPTION
    Walks one directory level at a time instead of Get-ChildItem -Recurse, so a
    directory whose name matches ExcludedSegments is never descended into. On a
    tree with a populated node_modules/, that is the difference between reading
    every file it contains and reading none of them.
    #>
    param (
        [Parameter(Mandatory)]
        [string] $Directory,

        [Parameter(Mandatory)]
        [string[]] $ExcludedSegment
    )

    Get-ChildItem -LiteralPath $Directory -File -Filter '*.md'

    foreach ($child in Get-ChildItem -LiteralPath $Directory -Directory) {
        if ($ExcludedSegment -contains $child.Name) {
            continue
        }
        Get-MarkdownFileWithoutExcludedSegment -Directory $child.FullName -ExcludedSegment $ExcludedSegment
    }
}

function Get-DocumentationFile {
    param (
        [Parameter(Mandatory)]
        [string[]] $SearchPath,

        [Parameter(Mandatory)]
        [string] $Root,

        [Parameter(Mandatory)]
        [hashtable] $Settings
    )

    $files = foreach ($item in $SearchPath) {
        $resolved = [IO.Path]::GetFullPath(
            $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($item)
        )

        if (Test-Path -LiteralPath $resolved -PathType Leaf) {
            Get-Item -LiteralPath $resolved
        }
        elseif (Test-Path -LiteralPath $resolved -PathType Container) {
            Get-MarkdownFileWithoutExcludedSegment -Directory $resolved -ExcludedSegment $Settings.ExcludedSegments
        }
        else {
            throw [System.IO.FileNotFoundException]::new(
                "Documentation path not found: '$resolved'."
            )
        }
    }

    # Comma keeps a single match an array instead of unrolling it to a scalar.
    return , @(
        $files |
            Where-Object { $_.Extension -eq '.md' } |
            Where-Object {
                -not (Test-ExcludedDocumentationPath `
                        -RelativePath (Get-RelativeDocumentationPath -FullPath $_.FullName -Root $Root) `
                        -Settings $Settings)
            } |
            Sort-Object FullName -Unique
    )
}

function Get-MaskedDocumentationLine {
    <#
    .SYNOPSIS
    Blanks code so rules apply to prose only, preserving line and column numbers.
    #>
    param (
        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [AllowEmptyString()]
        [string[]] $Line,

        [Parameter()]
        [switch] $MaskLinkTarget
    )

    $masked = [string[]]::new($Line.Count)
    $fenceMarker = $null

    for ($index = 0; $index -lt $Line.Count; $index++) {
        $current = $Line[$index]
        $fenceMatch = [regex]::Match($current, '^\s{0,3}(`{3,}|~{3,})')

        if ($fenceMarker) {
            # Inside a fence: blank everything, and close on a matching marker.
            $masked[$index] = ' ' * $current.Length
            if ($fenceMatch.Success -and $fenceMatch.Groups[1].Value[0] -eq $fenceMarker[0] -and
                $fenceMatch.Groups[1].Value.Length -ge $fenceMarker.Length) {
                $fenceMarker = $null
            }
            continue
        }

        if ($fenceMatch.Success) {
            $fenceMarker = $fenceMatch.Groups[1].Value
            $masked[$index] = ' ' * $current.Length
            continue
        }

        # Most prose lines contain none of the syntax masked below, so each
        # regex runs only when a cheap substring test says it could match.
        $value = $current

        # Inline code spans, longest runs first so ``a`b`` is handled correctly.
        if ($value.Contains('`')) {
            $value = [regex]::Replace($value, '(`+)(?:.*?)\1', { ' ' * $args[0].Length })
        }

        if ($MaskLinkTarget) {
            # Link and image targets plus bare URLs are addresses, not prose.
            if ($value.Contains('](')) {
                $value = [regex]::Replace($value, '\]\([^)]*\)', { ' ' * $args[0].Length })
            }
            if ($value.Contains(']:')) {
                $value = [regex]::Replace($value, '^\s{0,3}\[[^\]]+\]:\s*\S+', { ' ' * $args[0].Length })
            }
            if ($value.Contains('http://') -or $value.Contains('https://')) {
                $value = [regex]::Replace($value, '<?https?://\S+>?', { ' ' * $args[0].Length })
            }
        }

        $masked[$index] = $value
    }

    return , $masked
}

function ConvertTo-HeadingSlug {
    param (
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string] $Text
    )

    $value = $Text
    # Reduce inline markup to the text a reader sees before slugifying.
    $value = [regex]::Replace($value, '!?\[([^\]]*)\]\([^)]*\)', '$1')
    $value = [regex]::Replace($value, '[`*_~]', '')
    $value = $value.Trim().ToLowerInvariant()
    $value = [regex]::Replace($value, '[^a-z0-9 \-]', '')
    # One hyphen per space, not one per run of whitespace. GitHub strips the
    # punctuation and hyphenates each remaining space, so '## Phase 1 — Fixes'
    # anchors as '#phase-1--fixes' with the doubled hyphen the removed em dash
    # leaves behind. Collapsing here produced '#phase-1-fixes', so a file whose
    # anchors worked on GitHub failed this gate and vice versa -- and the same
    # files are read in both places.
    $value = [regex]::Replace($value, '\s', '-')

    return $value.Trim('-')
}

function Get-DocumentationAnchor {
    param (
        [Parameter(Mandatory)]
        [string] $FullPath
    )

    $lines = Get-CachedDocumentationLines -FullPath $FullPath
    $masked = Get-MaskedDocumentationLine -Line $lines
    $anchors = [System.Collections.Generic.HashSet[string]]::new(
        [System.StringComparer]::OrdinalIgnoreCase
    )
    $counts = @{}

    $headingPattern = '^\s{0,3}#{1,6}\s+(.+?)\s*$'

    for ($index = 0; $index -lt $lines.Count; $index++) {
        # An inline <a id="..."></a> is an anchor too, outside code. Tables and
        # retired sections use one so links to them outlive the heading.
        if ($masked[$index].Contains('<a')) {
            foreach ($inline in [regex]::Matches($masked[$index], '<a\s+id="([^"]+)"\s*>')) {
                $null = $anchors.Add($inline.Groups[1].Value)
            }
        }

        # The masked line only decides whether this is a heading outside a fence;
        # the text comes from the original, since inline code is part of the slug.
        if (-not [regex]::IsMatch($masked[$index], $headingPattern)) {
            continue
        }

        $heading = [regex]::Match($lines[$index], $headingPattern).Groups[1].Value

        # Docusaurus honors an explicit {#custom-id} over the generated slug.
        $explicit = [regex]::Match($heading, '\{#([^}]+)\}\s*$')
        if ($explicit.Success) {
            $null = $anchors.Add($explicit.Groups[1].Value)
            continue
        }

        $slug = ConvertTo-HeadingSlug -Text $heading
        if ([string]::IsNullOrWhiteSpace($slug)) {
            continue
        }

        # Repeated headings get -1, -2 suffixes, matching Docusaurus and GitHub.
        if ($counts.ContainsKey($slug)) {
            $counts[$slug]++
            $null = $anchors.Add("$slug-$($counts[$slug])")
        }
        else {
            $counts[$slug] = 0
            $null = $anchors.Add($slug)
        }
    }

    return , $anchors
}

$anchorCache = @{}
$pathExistsCache = @{}
$documentationLineCache = @{}

function Get-CachedDocumentationLines {
    <#
    .SYNOPSIS
    Reads each Markdown file at most once per run.

    .DESCRIPTION
    Anchor validation otherwise reopens files already scanned for links, which
    is expensive when the checkout lives on a sync provider.
    #>
    param (
        [Parameter(Mandatory)]
        [string] $FullPath
    )

    if (-not $documentationLineCache.ContainsKey($FullPath)) {
        $documentationLineCache[$FullPath] = [IO.File]::ReadAllLines($FullPath)
    }
    return , @($documentationLineCache[$FullPath])
}

function Test-CachedDocumentationPath {
    <#
    .SYNOPSIS
    Test-Path with the answer remembered for the rest of the run.

    .DESCRIPTION
    A corpus links to the same guide, asset or canonical page many times, and a
    filesystem probe dominates the gate on a synced checkout. The tree does not
    change during one run, so present and absent paths are both cached.
    #>
    param (
        [Parameter(Mandatory)]
        [string] $FullPath,

        [Parameter(Mandatory)]
        [hashtable] $Cache
    )

    if (-not $Cache.ContainsKey($FullPath)) {
        $Cache[$FullPath] = Test-Path -LiteralPath $FullPath
    }
    return [bool] $Cache[$FullPath]
}

function Test-DocumentationPathInsideRoot {
    <#
    .SYNOPSIS
    True when a resolved path lies at or below the repository root. Compared by
    path segment, not string prefix, so a sibling folder whose name starts with
    the root's name is outside too.
    #>
    param (
        [Parameter(Mandatory)]
        [string] $FullPath,

        [Parameter(Mandatory)]
        [string] $Root
    )

    # GetRelativePath climbs with '..' segments when the path leaves the root,
    # and returns the path itself, still rooted, when no relative form exists
    # (another drive on Windows).
    $fromRoot = [IO.Path]::GetRelativePath($Root, $FullPath)
    if ([IO.Path]::IsPathRooted($fromRoot)) {
        return $false
    }

    $first = $fromRoot.Split([char[]] @('\', '/'), 2)[0]
    return $first -ne '..'
}

function Get-CachedDocumentationAnchor {
    param (
        [Parameter(Mandatory)]
        [string] $FullPath,

        [Parameter(Mandatory)]
        [hashtable] $Cache
    )

    if (-not $Cache.ContainsKey($FullPath)) {
        $Cache[$FullPath] = Get-DocumentationAnchor -FullPath $FullPath
    }

    return , $Cache[$FullPath]
}

function New-DocumentationFinding {
    param (
        [Parameter(Mandatory)]
        [string] $RelativePath,

        [Parameter(Mandatory)]
        [int] $Line,

        [Parameter(Mandatory)]
        [int] $Column,

        [Parameter(Mandatory)]
        [string] $Severity,

        [Parameter(Mandatory)]
        [string] $Rule,

        [Parameter(Mandatory)]
        [string] $Message
    )

    return [pscustomobject]@{
        RelativePath = $RelativePath
        Line = $Line
        Column = $Column
        Severity = $Severity
        Rule = $Rule
        Message = $Message
    }
}

function Read-MarkdownInlineLink {
    <#
    .SYNOPSIS
        Extract the destination of every inline Markdown link on one line.

    .DESCRIPTION
        A scanner rather than a regular expression, because the bare destination
        form admits parentheses nested to arbitrary depth and that is not a
        regular language. The prior expression handled one level -- '(bar)' but
        not '((bar))' -- and a destination it could not match was skipped
        silently rather than reported, which looks identical to a check that
        passed.

        Handles both destination forms Markdown defines. An angle-bracket
        destination runs to its closing '>' and is the only way to write a
        target containing a space. A bare destination runs until whitespace or
        until the ')' that closes the link, tracking depth so an interior pair
        is consumed rather than mistaken for the close.

        Returns the destination without its angle brackets, and a 1-based column
        pointing at the destination itself rather than at the link.
    #>
    param (
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string] $Line
    )

    $found = @()

    foreach ($start in [regex]::Matches($Line, '!?\[[^\]]*\]\(')) {
        $i = $start.Index + $start.Length
        while ($i -lt $Line.Length -and [char]::IsWhiteSpace($Line[$i])) { $i++ }
        if ($i -ge $Line.Length) { continue }

        $valueStart = $i
        $value = $null

        if ($Line[$i] -eq '<') {
            $close = $Line.IndexOf('>', $i + 1)
            if ($close -lt 0) { continue }          # unterminated; not a link
            $valueStart = $i + 1
            $value = $Line.Substring($valueStart, $close - $valueStart)
            $i = $close + 1
        }
        else {
            $depth = 0
            while ($i -lt $Line.Length) {
                $char = $Line[$i]
                if ([char]::IsWhiteSpace($char)) { break }
                if ($char -eq '(') { $depth++ }
                elseif ($char -eq ')') {
                    if ($depth -eq 0) { break }     # this ')' closes the link
                    $depth--
                }
                $i++
            }
            if ($depth -ne 0) { continue }          # unbalanced; not a destination
            $value = $Line.Substring($valueStart, $i - $valueStart)
        }

        if ([string]::IsNullOrEmpty($value)) { continue }

        # An optional title may sit between the destination and the close.
        $j = $i
        while ($j -lt $Line.Length -and [char]::IsWhiteSpace($Line[$j])) { $j++ }
        if ($j -lt $Line.Length -and $Line[$j] -eq '"') {
            $close = $Line.IndexOf('"', $j + 1)
            if ($close -lt 0) { continue }
            $j = $close + 1
            while ($j -lt $Line.Length -and [char]::IsWhiteSpace($Line[$j])) { $j++ }
        }

        # Without a closing ')' this is not an inline link, so reporting its
        # "destination" would invent a finding the document does not contain.
        if ($j -ge $Line.Length -or $Line[$j] -ne ')') { continue }

        $found += [pscustomobject]@{
            Value = $value
            Column = $valueStart + 1
        }
    }

    return $found
}

function Test-DocumentationLink {
    param (
        [Parameter(Mandatory)]
        [System.IO.FileInfo] $File,

        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [AllowEmptyString()]
        [string[]] $MaskedLine,

        [Parameter(Mandatory)]
        [string] $Root,

        [Parameter(Mandatory)]
        [hashtable] $Cache,

        [Parameter(Mandatory)]
        [hashtable] $PathCache
    )

    $relativePath = Get-RelativeDocumentationPath -FullPath $File.FullName -Root $Root
    $directory = $File.DirectoryName

    for ($index = 0; $index -lt $MaskedLine.Count; $index++) {
        $lineNumber = $index + 1
        $targets = @()

        # Inline links are scanned rather than matched, because a bare
        # destination may nest parentheses to any depth and no character class
        # can follow that. See Read-MarkdownInlineLink.
        $targets += Read-MarkdownInlineLink -Line $MaskedLine[$index]

        foreach ($match in [regex]::Matches(
                $MaskedLine[$index],
                '^\s{0,3}\[[^\]]+\]:\s*(\S+)')) {
            $targets += [pscustomobject]@{
                Value = $match.Groups[1].Value
                Column = $match.Groups[1].Index + 1
            }
        }

        foreach ($target in $targets) {
            $value = $target.Value.Trim('<', '>')

            # Addresses this gate deliberately does not resolve. Site-absolute
            # routes are checked by the Docusaurus build's own broken-link pass.
            if ($value -match '^(https?|mailto|ftp):' -or $value.StartsWith('/')) {
                continue
            }

            $fragment = ''
            $filePart = $value
            $hashIndex = $value.IndexOf('#')
            if ($hashIndex -ge 0) {
                $fragment = $value.Substring($hashIndex + 1)
                $filePart = $value.Substring(0, $hashIndex)
            }

            if ([string]::IsNullOrEmpty($filePart)) {
                # Same-document anchor.
                $anchors = Get-CachedDocumentationAnchor -FullPath $File.FullName -Cache $Cache
                if ($fragment -and -not $anchors.Contains($fragment)) {
                    New-DocumentationFinding `
                        -RelativePath $relativePath `
                        -Line $lineNumber `
                        -Column $target.Column `
                        -Severity 'Error' `
                        -Rule 'MarkdownAnchor' `
                        -Message "No heading in this document produces the anchor '#$fragment'."
                }
                continue
            }

            $decoded = [uri]::UnescapeDataString($filePart)
            $resolved = [IO.Path]::GetFullPath((Join-Path $directory $decoded))

            # A target outside the repository resolves against whatever the
            # checking machine has there, so it is refused even when it exists.
            if (-not (Test-DocumentationPathInsideRoot -FullPath $resolved -Root $Root)) {
                New-DocumentationFinding `
                    -RelativePath $relativePath `
                    -Line $lineNumber `
                    -Column $target.Column `
                    -Severity 'Error' `
                    -Rule 'MarkdownLink' `
                    -Message "Link target '$filePart' resolves outside the repository root."
                continue
            }

            if (-not (Test-CachedDocumentationPath -FullPath $resolved -Cache $PathCache)) {
                New-DocumentationFinding `
                    -RelativePath $relativePath `
                    -Line $lineNumber `
                    -Column $target.Column `
                    -Severity 'Error' `
                    -Rule 'MarkdownLink' `
                    -Message "Link target '$filePart' does not exist."
                continue
            }

            if ($fragment -and $resolved.EndsWith('.md', [StringComparison]::OrdinalIgnoreCase)) {
                $anchors = Get-CachedDocumentationAnchor -FullPath $resolved -Cache $Cache
                if (-not $anchors.Contains($fragment)) {
                    New-DocumentationFinding `
                        -RelativePath $relativePath `
                        -Line $lineNumber `
                        -Column $target.Column `
                        -Severity 'Error' `
                        -Rule 'MarkdownAnchor' `
                        -Message "Link target '$filePart' has no heading producing the anchor '#$fragment'."
                }
            }
        }
    }
}

function Test-DocumentationTerminology {
    param (
        [Parameter(Mandatory)]
        [System.IO.FileInfo] $File,

        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [AllowEmptyString()]
        [string[]] $MaskedLine,

        [Parameter(Mandatory)]
        [string] $Root,

        [Parameter()]
        [regex] $Matcher,

        [Parameter(Mandatory)]
        [System.Collections.Generic.Dictionary[string, string]] $RequiredByVariant
    )

    if ($null -eq $Matcher) {
        return
    }

    $relativePath = Get-RelativeDocumentationPath -FullPath $File.FullName -Root $Root

    for ($index = 0; $index -lt $MaskedLine.Count; $index++) {
        foreach ($match in $Matcher.Matches($MaskedLine[$index])) {
            $variant = $match.Groups['variant'].Value
            New-DocumentationFinding `
                -RelativePath $relativePath `
                -Line ($index + 1) `
                -Column ($match.Index + 1) `
                -Severity 'Warning' `
                -Rule 'Terminology' `
                -Message "Use '$($RequiredByVariant[$variant])' instead of '$variant'."
        }
    }
}

function Test-GeneratedDocumentationFile {
    <#
    .SYNOPSIS
    Reports a generated file whose committed copy no longer matches its source.
    #>
    param (
        [Parameter(Mandatory)]
        [hashtable] $Definition,

        [Parameter(Mandatory)]
        [string] $Root
    )

    # Repository configuration uses paths relative to the root; an absolute path
    # is honored as-is so a fixture can point somewhere else entirely.
    $resolve = {
        param([string] $Value)
        if ([IO.Path]::IsPathRooted($Value)) { $Value } else { Join-Path $Root $Value }
    }

    $generatedPath = & $resolve $Definition.Path
    $sourcePath = & $resolve $Definition.Source
    $generatorPath = & $resolve $Definition.Generator

    foreach ($required in @($generatedPath, $sourcePath, $generatorPath)) {
        if (-not (Test-Path -LiteralPath $required -PathType Leaf)) {
            New-DocumentationFinding `
                -RelativePath $Definition.Path `
                -Line 1 `
                -Column 1 `
                -Severity 'Error' `
                -Rule 'GeneratedFile' `
                -Message "Cannot check generated file: '$required' does not exist."
            return
        }
    }

    # Splatting needs a variable; an inline hashtable would be passed positionally.
    $generatorArguments = @{ $Definition.SourceParameter = $sourcePath }

    # Optional per-project values, such as the front matter title or the site
    # origin to rewrite. Kept in configuration so the generator itself stays
    # free of any one project's details.
    if ($Definition.ContainsKey('Arguments') -and $Definition.Arguments) {
        foreach ($argument in $Definition.Arguments.GetEnumerator()) {
            $generatorArguments[$argument.Key] = $argument.Value
        }
    }

    $expected = (& $generatorPath @generatorArguments) -join "`n"
    $actual = ([IO.File]::ReadAllText($generatedPath)) -replace "`r`n?", "`n"

    if ($expected.TrimEnd("`n") -ceq $actual.TrimEnd("`n")) {
        return
    }

    # Name the first differing line so the fix is obvious without a diff tool.
    $expectedLines = $expected -split "`n"
    $actualLines = $actual -split "`n"
    $limit = [Math]::Max($expectedLines.Count, $actualLines.Count)
    $firstDifference = $limit
    for ($i = 0; $i -lt $limit; $i++) {
        $e = if ($i -lt $expectedLines.Count) { $expectedLines[$i] } else { $null }
        $a = if ($i -lt $actualLines.Count) { $actualLines[$i] } else { $null }
        if ($e -cne $a) {
            $firstDifference = $i
            break
        }
    }

    New-DocumentationFinding `
        -RelativePath $Definition.Path `
        -Line ($firstDifference + 1) `
        -Column 1 `
        -Severity 'Error' `
        -Rule 'GeneratedFile' `
        -Message (
            "Generated from '$($Definition.Source)' but the committed copy differs. " +
            "Regenerate it, then commit the result."
        )
}

$documentationFiles = Get-DocumentationFile `
    -SearchPath $Path `
    -Root $repositoryRoot `
    -Settings $settings

$findings = @(
    if ($settings.Contains('GeneratedFiles')) {
        foreach ($generated in $settings.GeneratedFiles) {
            Test-GeneratedDocumentationFile -Definition $generated -Root $repositoryRoot
        }
    }

    foreach ($file in $documentationFiles) {
        $lines = Get-CachedDocumentationLines -FullPath $file.FullName

        Test-DocumentationLink `
            -File $file `
            -MaskedLine (Get-MaskedDocumentationLine -Line $lines) `
            -Root $repositoryRoot `
            -Cache $anchorCache `
            -PathCache $pathExistsCache

        Test-DocumentationTerminology `
            -File $file `
            -MaskedLine (Get-MaskedDocumentationLine -Line $lines -MaskLinkTarget) `
            -Root $repositoryRoot `
            -Matcher $terminologyMatcher `
            -RequiredByVariant $terminologyByVariant
    }
)

if ($findings.Count -gt 0) {
    foreach ($finding in $findings | Sort-Object RelativePath, Line, Column, Rule) {
        Write-Host (
            "$($finding.RelativePath):$($finding.Line):$($finding.Column) " +
            "[$($finding.Severity)] $($finding.Rule): $($finding.Message)"
        )
    }
}

# Only 'Warning' is non-blocking. Anything else blocks, rather than matching
# 'Error' exactly -- a rule added later with a new or mistyped severity should
# fail loudly instead of being silently reported and passed over.
$warningFindings = @($findings | Where-Object Severity -eq 'Warning')
$blockingFindings = @($findings | Where-Object Severity -ne 'Warning')

if ($blockingFindings.Count -gt 0) {
    throw (
        "Documentation checks failed with $($blockingFindings.Count) error(s), " +
        "$($warningFindings.Count) warning(s)."
    )
}

if ($TreatWarningsAsErrors -and $warningFindings.Count -gt 0) {
    throw "Documentation checks failed with $($warningFindings.Count) warning(s) (-TreatWarningsAsErrors)."
}

if ($warningFindings.Count -gt 0) {
    Write-Host (
        "Documentation checks passed across $($documentationFiles.Count) Markdown file(s), " +
        "with $($warningFindings.Count) warning(s)."
    ) -ForegroundColor Yellow
}
else {
    Write-Host (
        "Documentation checks passed across $($documentationFiles.Count) Markdown file(s)."
    ) -ForegroundColor Green
}
