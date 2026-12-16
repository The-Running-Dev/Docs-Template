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

A project can also set SizeBudgets in its rules file (a byte limit per file glob,
with reasoned exemptions) and list project scripts under Extensions, which add
checks the template does not know. See DocumentationRules.psd1.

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

function Test-DocumentationCoverageFloorScope {
    <#
    .SYNOPSIS
    C11/S10.8: the checked-in coverage floor is a lower bound on unit-only coverage, blind to
    live evidence, and no document may present it as a measure of the library's proven, tested,
    or verified behaviour. This is a gate rule over any document, not a sixth Claim subject.

    .DESCRIPTION
    Flags a line that mentions the coverage floor alongside a proven/tested/verified claim about
    the library without also carrying the disclaiming vocabulary ('unit-only', 'unit only',
    'lower bound', or 'blind') on the same line. Line-scoped, like Terminology above: a paragraph
    that makes both the claim and the disclaimer needs to say so in one place, not split the
    disclaimer into a sentence a reader - or this rule - might not reach.

    Checked only over $Settings.Claims.Scope, the same consumer-facing document set the Claim
    rules below use. design/90-decisions.md and design/20-contract.md are this system's own
    definition of 'proven'/'verified'/'tested' evidence and legitimately use that vocabulary
    densely when discussing the floor itself; they are not a support claim a package consumer
    reads, and scanning them here would flag the design record, not a drifted document.
    #>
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
        [hashtable] $Settings
    )

    $relativePath = Get-RelativeDocumentationPath -FullPath $File.FullName -Root $Root

    if (-not $Settings.Contains('Claims') -or @($Settings.Claims.Scope) -notcontains $relativePath) {
        return
    }

    $floorPattern = '(?i)\bcoverage\b.{0,40}\bfloor\b|\bfloor\b.{0,40}\bcoverage\b'
    $claimPattern = '(?i)\b(proves?|proven|tested|verified)\b'
    $disclaimerPattern = '(?i)unit-only|unit only|lower bound|blind'

    for ($index = 0; $index -lt $MaskedLine.Count; $index++) {
        $line = $MaskedLine[$index]
        if ([regex]::IsMatch($line, $floorPattern) -and
            [regex]::IsMatch($line, $claimPattern) -and
            -not [regex]::IsMatch($line, $disclaimerPattern)) {
            New-DocumentationFinding `
                -RelativePath $relativePath `
                -Line ($index + 1) `
                -Column 1 `
                -Severity 'Error' `
                -Rule 'CoverageFloorScope' `
                -Message (
                    'The coverage floor is presented alongside a proven/tested/verified claim ' +
                    "without stating it's a unit-only lower bound blind to live evidence (C11)."
                )
        }
    }
}

function Test-DocumentationClaim {
    <#
    .SYNOPSIS
    Validates the authored support-claim records against C1/C2 (design/20-contract.md):
    one canonical owner per subject, a valid strength, evidence sufficient for that
    strength, and no restatement of a strength outside its owner.

    .DESCRIPTION
    A Claim is declared as an HTML comment so it renders invisibly in both GitHub and
    Docusaurus:

        <!-- claim:consumer-architecture
        strength: contract-checked
        evidence: ArchitectureTest, PackageTest
        -->

    Ownership, strength, and evidence-sufficiency are checked structurally against
    $Settings.Claims; this never fetches a live run to confirm the reference is
    accurate (Public surface § Build and workflow commands), only that it names a
    recognized gate capable of the claimed strength.
    #>
    param (
        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [System.IO.FileInfo[]] $File,

        [Parameter(Mandatory)]
        [string] $Root,

        [Parameter(Mandatory)]
        [hashtable] $Settings
    )

    if (-not $Settings.Contains('Claims')) {
        return
    }

    $claims = $Settings.Claims
    $owners = $claims.Owners
    $scope = @($claims.Scope)
    $strengthRank = @{ 'unvalidated' = 0; 'contract-checked' = 1; 'executed' = 2 }

    # S10.3: docs/docs/index.md is a rendering of README.md (GeneratedFiles, checked
    # separately by Test-GeneratedDocumentationFile), not a second authored owner - so it
    # carries the same <!-- claim: --> blocks as README.md by construction and must not be
    # scanned as if it declared them itself.
    $generatedPaths = if ($Settings.Contains('GeneratedFiles')) {
        @($Settings.GeneratedFiles | ForEach-Object { $_.Path })
    } else {
        @()
    }

    $blockPattern = '(?ms)<!--\s*claim:(?<subject>[a-z0-9-]+)\s*(?<body>.*?)-->'
    $strengthLinePattern = '(?im)^\s*strength:\s*(?<value>\S+)\s*$'
    $evidenceLinePattern = '(?im)^\s*evidence:\s*(?<value>.*)$'

    # C2's strength vocabulary asserted in prose rather than through the block above -
    # e.g. "ARM64 support remains unvalidated" typed directly into a document that does
    # not own that subject. Only checked in files that own no Claim at all (Owners'
    # values): an owner file legitimately uses this vocabulary for its own subject, and
    # disambiguating "its own subject" from "someone else's" in free text is exactly the
    # aspirational-wording problem this gate exists to catch, not solve by guessing.
    $restatementPattern = '(?i)\b(?:is|are|remain|remains|stays|stay)\s+(?:executed|contract-checked|unvalidated)\b'
    $ownerFiles = @($owners.Values | Sort-Object -Unique)

    $subjectLocations = @{}

    foreach ($f in $File) {
        $relativePath = Get-RelativeDocumentationPath -FullPath $f.FullName -Root $Root
        if ($scope -notcontains $relativePath -or $generatedPaths -contains $relativePath) {
            continue
        }

        $raw = [IO.File]::ReadAllText($f.FullName) -replace "`r`n?", "`n"

        foreach ($match in [regex]::Matches($raw, $blockPattern)) {
            $subject = $match.Groups['subject'].Value
            $body = $match.Groups['body'].Value
            $line = ($raw.Substring(0, $match.Index) -split "`n").Count

            if (-not $subjectLocations.ContainsKey($subject)) {
                $subjectLocations[$subject] = @()
            }
            $subjectLocations[$subject] += $relativePath

            $expectedOwner = if ($owners.ContainsKey($subject)) { $owners[$subject] } else { $null }
            $isMisplaced = (-not $expectedOwner) -or ($relativePath -ne $expectedOwner)
            $isRepeated = @($subjectLocations[$subject] | Where-Object { $_ -eq $relativePath }).Count -gt 1

            if ($isMisplaced -or $isRepeated) {
                New-DocumentationFinding `
                    -RelativePath $relativePath `
                    -Line $line `
                    -Column 1 `
                    -Severity 'Error' `
                    -Rule 'ClaimDuplicateOwner' `
                    -Message (
                        "Claim subject '$subject' is declared here, but its single canonical " +
                        "owner is $(if ($expectedOwner) { "'$expectedOwner'" } else { 'unassigned' })."
                    )
                continue
            }

            $strengthMatch = [regex]::Match($body, $strengthLinePattern)
            $strength = if ($strengthMatch.Success) { $strengthMatch.Groups['value'].Value.ToLowerInvariant() } else { $null }

            if (-not $strength -or -not $strengthRank.ContainsKey($strength)) {
                New-DocumentationFinding `
                    -RelativePath $relativePath `
                    -Line $line `
                    -Column 1 `
                    -Severity 'Error' `
                    -Rule 'ClaimInvalidStrength' `
                    -Message (
                        "Claim subject '$subject' has strength " +
                        "$(if ($strength) { "'$strength'" } else { '(missing)' }), " +
                        "not one of: $($strengthRank.Keys -join ', ')."
                    )
                continue
            }

            $evidenceMatch = [regex]::Match($body, $evidenceLinePattern)
            $evidenceText = if ($evidenceMatch.Success) { $evidenceMatch.Groups['value'].Value.Trim() } else { '' }

            if ($strength -ne 'unvalidated' -and [string]::IsNullOrWhiteSpace($evidenceText)) {
                New-DocumentationFinding `
                    -RelativePath $relativePath `
                    -Line $line `
                    -Column 1 `
                    -Severity 'Error' `
                    -Rule 'ClaimMissingEvidence' `
                    -Message "Claim subject '$subject' claims '$strength' but cites no evidence."
                continue
            }

            if ($strength -ne 'unvalidated') {
                $bestRank = -1
                foreach ($token in $claims.EvidenceTokens) {
                    $tokenPattern = '(?<![\w-])' + [regex]::Escape($token.Token) + '(?![\w-])'
                    if ([regex]::IsMatch($evidenceText, $tokenPattern) -and $strengthRank.ContainsKey($token.MaxStrength)) {
                        if ($strengthRank[$token.MaxStrength] -gt $bestRank) {
                            $bestRank = $strengthRank[$token.MaxStrength]
                        }
                    }
                }

                if ($bestRank -lt $strengthRank[$strength]) {
                    New-DocumentationFinding `
                        -RelativePath $relativePath `
                        -Line $line `
                        -Column 1 `
                        -Severity 'Error' `
                        -Rule 'ClaimInsufficientEvidence' `
                        -Message (
                            "Claim subject '$subject' claims '$strength' but its evidence " +
                            "('$evidenceText') names no gate capable of that strength."
                        )
                }
            }
        }

        if ($ownerFiles -notcontains $relativePath) {
            $lines = $raw -split "`n"
            $masked = Get-MaskedDocumentationLine -Line $lines -MaskLinkTarget

            for ($index = 0; $index -lt $masked.Count; $index++) {
                foreach ($restated in [regex]::Matches($masked[$index], $restatementPattern)) {
                    New-DocumentationFinding `
                        -RelativePath $relativePath `
                        -Line ($index + 1) `
                        -Column ($restated.Index + 1) `
                        -Severity 'Error' `
                        -Rule 'ClaimRestatement' `
                        -Message (
                            "'$($restated.Value)' restates a claim's strength in a document " +
                            'that owns no Claim subject. Link to the canonical statement instead.'
                        )
                }
            }
        }
    }
}

function ConvertTo-GlobRegex {
    <#
    .SYNOPSIS
    Compiles a root-relative glob to an anchored regex: `**` crosses directories, `*` does not.
    #>
    param (
        [Parameter(Mandatory)]
        [string] $Glob
    )

    $pattern = [regex]::Escape($Glob).Replace('\*\*/', '(?:.*/)?').Replace('\*\*', '.*').Replace('\*', '[^/]*')
    return [regex]::new("^$pattern$", [Text.RegularExpressions.RegexOptions]::CultureInvariant)
}

function Test-SizeBudget {
    <#
    .SYNOPSIS
    Reports a file over the byte budget its glob sets, and an exemption that gives no reason.
    #>
    param (
        [Parameter(Mandatory)]
        [System.IO.FileInfo[]] $File,

        [Parameter(Mandatory)]
        [string] $Root,

        [Parameter(Mandatory)]
        [hashtable] $Settings,

        [Parameter(Mandatory)]
        [string] $RulesPath
    )

    if (-not $Settings.Contains('SizeBudgets')) {
        return
    }

    $rulesRelative = Get-RelativeDocumentationPath -FullPath $RulesPath -Root $Root

    foreach ($budget in $Settings.SizeBudgets) {
        $severity = if ($budget.Contains('Severity')) { $budget.Severity } else { 'Error' }
        $exempt = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)

        if ($budget.Contains('Exemptions')) {
            foreach ($exemption in $budget.Exemptions) {
                if (-not $exemption.Contains('Reason') -or [string]::IsNullOrWhiteSpace($exemption.Reason)) {
                    New-DocumentationFinding `
                        -RelativePath $rulesRelative `
                        -Line 1 `
                        -Column 1 `
                        -Severity 'Error' `
                        -Rule 'SizeBudget' `
                        -Message (
                            "Exemption '$($exemption.Path)' from the '$($budget.Path)' budget has no Reason. " +
                            'Every exemption states why it is one.'
                        )
                    continue
                }

                [void] $exempt.Add($exemption.Path)
            }
        }

        $matcher = ConvertTo-GlobRegex -Glob $budget.Path

        foreach ($candidate in $File) {
            $relative = Get-RelativeDocumentationPath -FullPath $candidate.FullName -Root $Root

            if (-not $matcher.IsMatch($relative) -or $exempt.Contains($relative)) {
                continue
            }

            if ($candidate.Length -gt $budget.Bytes) {
                New-DocumentationFinding `
                    -RelativePath $relative `
                    -Line 1 `
                    -Column 1 `
                    -Severity $severity `
                    -Rule 'SizeBudget' `
                    -Message (
                        "File is $($candidate.Length) bytes, over the $($budget.Bytes)-byte budget for " +
                        "'$($budget.Path)'. Partition it, or add an exemption with a reason to '$rulesRelative'."
                    )
            }
        }
    }
}

function Invoke-DocumentationExtension {
    <#
    .SYNOPSIS
    Runs the project scripts the rules file lists under Extensions and returns their findings.

    .DESCRIPTION
    An extension is a project-owned script, named relative to the repository root, that adds
    checks the template does not know: rules about one project's own generated files, its own
    registers, its own layout. It is invoked as `& <script> -Context <hashtable>` and emits
    findings built with New-DocumentationFinding, which it can call because it runs as a child
    of this script. The context carries:

        Root          Repository root.
        File          The Markdown files this run scans (FileInfo[]).
        Settings      The parsed rules file.
        SettingsPath  Where it was read from.
        AnchorCache   The heading-anchor cache, for Get-CachedDocumentationAnchor.
        MaskedLine    Lines per file full path, with code and link targets masked, the form
                      link checks read.

    A script that is missing, resolves outside the repository, throws, or emits something that
    is not a finding is itself a finding, never a skipped check: a check that quietly stops
    running looks identical to one that passes.
    #>
    param (
        [Parameter(Mandatory)]
        [hashtable] $Settings,

        [Parameter(Mandatory)]
        [string] $Root,

        [Parameter(Mandatory)]
        [string] $RulesPath,

        [Parameter(Mandatory)]
        [hashtable] $Context
    )

    if (-not $Settings.Contains('Extensions')) {
        return
    }

    $rulesRelative = Get-RelativeDocumentationPath -FullPath $RulesPath -Root $Root

    foreach ($extension in @($Settings.Extensions)) {
        $full = [IO.Path]::GetFullPath((Join-Path $Root $extension))

        $problem = if (-not (Test-DocumentationPathInsideRoot -FullPath $full -Root $Root)) {
            "Extension '$extension' resolves outside the repository root."
        }
        elseif (-not (Test-Path -LiteralPath $full -PathType Leaf)) {
            "Extension '$extension' does not exist."
        }

        if ($problem) {
            New-DocumentationFinding `
                -RelativePath $rulesRelative `
                -Line 1 `
                -Column 1 `
                -Severity 'Error' `
                -Rule 'Extension' `
                -Message $problem
            continue
        }

        try {
            $results = @(& $full -Context $Context)
        }
        catch {
            New-DocumentationFinding `
                -RelativePath $extension `
                -Line 1 `
                -Column 1 `
                -Severity 'Error' `
                -Rule 'Extension' `
                -Message "Extension failed: $($_.Exception.Message)"
            continue
        }

        foreach ($result in $results) {
            $names = @(if ($null -ne $result) { $result.PSObject.Properties.Name })
            $isFinding = $names.Count -gt 0 -and
                @('RelativePath', 'Line', 'Column', 'Severity', 'Rule', 'Message').Where({ $names -notcontains $_ }).Count -eq 0

            if ($isFinding) {
                $result
            }
            else {
                New-DocumentationFinding `
                    -RelativePath $extension `
                    -Line 1 `
                    -Column 1 `
                    -Severity 'Error' `
                    -Rule 'Extension' `
                    -Message 'Extension emitted output that is not a finding. Build findings with New-DocumentationFinding.'
            }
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

$maskedByPath = @{}

$findings = @(
    if ($settings.Contains('GeneratedFiles')) {
        foreach ($generated in $settings.GeneratedFiles) {
            Test-GeneratedDocumentationFile -Definition $generated -Root $repositoryRoot
        }
    }

    Test-SizeBudget `
        -File $documentationFiles `
        -Root $repositoryRoot `
        -Settings $settings `
        -RulesPath $SettingsPath

    foreach ($file in $documentationFiles) {
        $lines = Get-CachedDocumentationLines -FullPath $file.FullName
        $maskedLinks = Get-MaskedDocumentationLine -Line $lines
        $maskedByPath[$file.FullName] = $maskedLinks

        Test-DocumentationLink `
            -File $file `
            -MaskedLine $maskedLinks `
            -Root $repositoryRoot `
            -Cache $anchorCache `
            -PathCache $pathExistsCache

        $maskedProse = Get-MaskedDocumentationLine -Line $lines -MaskLinkTarget

        Test-DocumentationTerminology `
            -File $file `
            -MaskedLine $maskedProse `
            -Root $repositoryRoot `
            -Matcher $terminologyMatcher `
            -RequiredByVariant $terminologyByVariant

        Test-DocumentationCoverageFloorScope `
            -File $file `
            -MaskedLine $maskedProse `
            -Root $repositoryRoot `
            -Settings $settings
    }

    Test-DocumentationClaim `
        -File $documentationFiles `
        -Root $repositoryRoot `
        -Settings $settings

    Invoke-DocumentationExtension `
        -Settings $settings `
        -Root $repositoryRoot `
        -RulesPath $SettingsPath `
        -Context @{
            Root = $repositoryRoot
            File = $documentationFiles
            Settings = $settings
            SettingsPath = $SettingsPath
            AnchorCache = $anchorCache
            MaskedLine = $maskedByPath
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
