<#
.SYNOPSIS
    Extracts the winget package ids a package depends on from `winget show` output.
.DESCRIPTION
    Real output nests the ids two levels down and annotates them with a version constraint:

        Installer:
          Dependencies:
            - Package Dependencies:
                Microsoft.UI.Xaml.2.8 [>= 8.2306.22001.0]

    Only recognized, localized dependency sections are parsed. Each nested line must be a complete
    package id with an optional bracketed version constraint; arbitrary prose, comma lists, Windows
    Features, Windows Libraries and other unrelated sections never become dependencies. The legacy
    inline "Dependencies: Foo.Bar, Baz.Qux" form is accepted only under a dependency heading.
#>
function ConvertFrom-WinGetDependencyOutput {
    [CmdletBinding()]
    param([AllowEmptyString()][string]$Output)

    $dependencies = [System.Collections.Generic.List[string]]::new()
    if ([string]::IsNullOrWhiteSpace($Output)) {
        return $dependencies.ToArray()
    }

    # Keep the source ASCII-compatible for Windows PowerShell 5.1, which otherwise misreads UTF-8
    # files without a BOM. Non-ASCII headings are assembled from their Unicode code points.
    $dependencyHeadings = @(
        'Dependencies', 'Package Dependencies'
        ('Abh' + [char]0xE4 + 'ngigkeiten'), ('Paketabh' + [char]0xE4 + 'ngigkeiten')
        ('D' + [char]0xE9 + 'pendances'), ('D' + [char]0xE9 + 'pendances du package'), ('D' + [char]0xE9 + 'pendances du paquet')
        (-join (0x4F9B, 0x5B58, 0x95A2, 0x4FC2 | ForEach-Object { [char]$_ }))
        (-join (0x4F9B, 0x5B58, 0x6027 | ForEach-Object { [char]$_ }))
        (-join (0x30D1, 0x30C3, 0x30B1, 0x30FC, 0x30B8, 0x4F9B, 0x5B58, 0x95A2, 0x4FC2 | ForEach-Object { [char]$_ }))
        (-join (0xC885, 0xC18D, 0xC131 | ForEach-Object { [char]$_ }))
        (-join (0xC758, 0xC874, 0xC131 | ForEach-Object { [char]$_ }))
        (-join (0xD328, 0xD0A4, 0xC9C0, 0x20, 0xC885, 0xC18D, 0xC131 | ForEach-Object { [char]$_ }))
        (-join (0x4F9D, 0x8D56, 0x9879 | ForEach-Object { [char]$_ }))
        (-join (0x4F9D, 0x8D56, 0x5173, 0x7CFB | ForEach-Object { [char]$_ }))
        (-join (0x5305, 0x4F9D, 0x8D56, 0x9879 | ForEach-Object { [char]$_ }))
        (-join (0x5305, 0x4F9D, 0x8D56, 0x5173, 0x7CFB | ForEach-Object { [char]$_ }))
        (-join (0x76F8, 0x4F9D, 0x6027 | ForEach-Object { [char]$_ }))
        (-join (0x5957, 0x4EF6, 0x76F8, 0x4F9D, 0x6027 | ForEach-Object { [char]$_ }))
    )

    function Add-DependencyValue {
        param([string]$Value, [switch]$InlineList)

        $cleanValue = $Value.Trim() -replace '^[\-\*]\s*', ''
        if ([string]::IsNullOrWhiteSpace($cleanValue) -or $cleanValue -match '^(?i:none|no dependencies)$') {
            return
        }

        $values = if ($InlineList) { @($cleanValue -split '[,;]') } else { @($cleanValue) }
        $parsedValues = [System.Collections.Generic.List[string]]::new()
        foreach ($part in $values) {
            $candidate = $part.Trim()
            if ([string]::IsNullOrWhiteSpace($candidate)) { continue }
            if ($candidate -notmatch '^(?<id>[A-Za-z0-9][A-Za-z0-9._+-]+)(?:\s*\[[^\]\r\n]+\])?\s*$') {
                # Never salvage a package-shaped fragment from arbitrary prose or a mixed list.
                if ($InlineList) { return }
                continue
            }
            $parsedValues.Add($Matches['id'])
        }

        foreach ($dependency in $parsedValues) {
            $duplicate = $false
            foreach ($existing in $dependencies) {
                if ($existing.Equals($dependency, [System.StringComparison]::OrdinalIgnoreCase)) {
                    $duplicate = $true
                    break
                }
            }
            if (-not $duplicate) {
                $dependencies.Add($dependency)
            }
        }
    }

    $activeDependencyIndent = $null
    foreach ($line in ($Output -split "`r?`n")) {
        $trimmed = $line.Trim()
        if ([string]::IsNullOrWhiteSpace($trimmed)) { continue }
        $indent = $line.Length - $line.TrimStart().Length
        $headingText = $trimmed -replace '^[\-\*]\s*', ''

        if ($headingText -match '^(?<name>[^:\uFF1A]+?)\s*[:\uFF1A]\s*(?<value>.*)$') {
            $sectionName = $Matches['name'].Trim()
            if ($dependencyHeadings -contains $sectionName) {
                $activeDependencyIndent = $indent
                $inlineValue = $Matches['value']
                if (-not [string]::IsNullOrWhiteSpace($inlineValue)) {
                    Add-DependencyValue -Value $inlineValue -InlineList
                }
            }
            else {
                # Any sibling or nested non-dependency heading ends package parsing. This also
                # excludes localized Windows Features/Libraries sections without guessing prose.
                $activeDependencyIndent = $null
            }
            continue
        }

        if ($dependencyHeadings -contains $headingText) {
            $activeDependencyIndent = $indent
            continue
        }
        if ($null -eq $activeDependencyIndent) { continue }
        if ($indent -le $activeDependencyIndent) {
            $activeDependencyIndent = $null
            continue
        }

        Add-DependencyValue -Value $trimmed
    }

    return $dependencies.ToArray()
}

<#
.SYNOPSIS
    Retrieves package dependencies from WinGet.

.DESCRIPTION
    Queries WinGet to get the direct dependencies for a specific package. Returns a
    PSCustomObject containing the package ID, array of dependency IDs, and success flag.

.PARAMETER PackageId
    The package identifier to query dependencies for.

.PARAMETER Version
    Optional specific version to query dependencies for.
#>
function Get-PackageDependencies {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$PackageId,
        [string]$Version = ""
    )

    try {
        $wingetArgs = @('show', '--id', $PackageId, '--exact')
        if ($Version) { $wingetArgs += @('--version', $Version) }

        if (Get-Command -Name Get-WinGetArguments -ErrorAction SilentlyContinue) {
            $wingetArgs = Get-WinGetArguments -BaseArgs $wingetArgs -CommandName 'show'
            if ($wingetArgs -notcontains '--disable-interactivity') {
                $wingetArgs += '--disable-interactivity'
            }
        }
        elseif ($wingetArgs -notcontains '--disable-interactivity') {
            $wingetArgs += '--disable-interactivity'
        }

        $result = Invoke-WinGetCommand -Arguments $wingetArgs -TimeoutSeconds 60 -RetryCount 1
        if (-not $result.Success) {
            return [PSCustomObject]@{ PackageId = $PackageId; Dependencies = @(); Success = $false }
        }

        $deps = @(ConvertFrom-WinGetDependencyOutput -Output $result.Output)

        return [PSCustomObject]@{ PackageId = $PackageId; Dependencies = $deps; Success = $true }
    }
    catch {
        Write-Debug ("Failed to get dependencies for ${PackageId}: " + $_.Exception.Message)
        return [PSCustomObject]@{ PackageId = $PackageId; Dependencies = @(); Success = $false }
    }
}

<#
.SYNOPSIS
    Builds a dependency graph for a collection of applications.

.DESCRIPTION
    Constructs a directed graph of package dependencies using iterative traversal to avoid
    stack overflow. Resolves transitive dependencies up to MaxDepth and tracks dependents for
    each package. Detects and warns about circular dependencies.

.PARAMETER Applications
    The applications to build the dependency graph for.

.PARAMETER MaxDepth
    Maximum depth for dependency traversal (default: 10).

.PARAMETER MaxNodes
    Maximum number of nodes in the graph (default: 1000).
#>
function New-DependencyGraph {
    [CmdletBinding()]
    [OutputType([System.Collections.Generic.Dictionary[string, object]])]
    param(
        [Parameter(Mandatory)][ApplicationInfo[]]$Applications,
        [int]$MaxDepth = 10,
        [int]$MaxNodes = 1000
    )

    # WinGet package identity is case-insensitive. Use that comparer for every identity-keyed
    # collection; otherwise "B.App" and "b.app" become duplicate nodes and bypass MaxNodes.
    $nodes = [System.Collections.Generic.Dictionary[string, object]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $visited = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $dependencyCache = [System.Collections.Generic.Dictionary[string, string[]]]::new([System.StringComparer]::Ordinal)
    $selectedApplications = [System.Collections.Generic.Dictionary[string, object]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $selectedOrder = [System.Collections.Generic.List[string]]::new()

    function Add-GraphIdentity {
        param([System.Collections.Generic.List[string]]$Values, [string]$Identity)
        foreach ($existing in $Values) {
            if ($existing.Equals($Identity, [System.StringComparison]::OrdinalIgnoreCase)) { return }
        }
        [void]$Values.Add($Identity)
    }

    # Resolve selected versions before traversal. A dependency can encounter a selected package
    # before its root stack entry, and duplicate selections must not silently choose a version.
    foreach ($app in $Applications) {
        $packageId = ([string]$app.PackageId).Trim()
        $selectedVersion = ''
        $registryPinFound = $false
        if ($Script:State -and $Script:State.PinRegistry) {
            foreach ($pinKey in @($Script:State.PinRegistry.Keys)) {
                if ([string]$pinKey -eq $packageId) {
                    $registryPinFound = $true
                    $selectedVersion = [string]$Script:State.PinRegistry[$pinKey]
                    break
                }
            }
        }
        if (-not $registryPinFound) {
            if ($app.PSObject.Properties['PinnedVersion'] -and -not [string]::IsNullOrWhiteSpace([string]$app.PinnedVersion)) {
                $selectedVersion = ([string]$app.PinnedVersion).Trim()
            }
            elseif (-not [string]::IsNullOrWhiteSpace([string]$app.DesiredVersion)) {
                $selectedVersion = ([string]$app.DesiredVersion).Trim()
            }
        }

        if ($selectedApplications.ContainsKey($packageId)) {
            $existing = $selectedApplications[$packageId]
            if (-not [string]::IsNullOrWhiteSpace($existing.Version) -and
                -not [string]::IsNullOrWhiteSpace($selectedVersion) -and
                -not $existing.Version.Equals($selectedVersion, [System.StringComparison]::Ordinal)) {
                throw [System.InvalidOperationException]::new(
                    "Conflicting selected versions for package '$packageId': '$($existing.Version)' and '$selectedVersion'.")
            }
            if ([string]::IsNullOrWhiteSpace($existing.Version) -and -not [string]::IsNullOrWhiteSpace($selectedVersion)) {
                $existing.Version = $selectedVersion
            }
            continue
        }

        $selectedApplications[$packageId] = @{ PackageId = $packageId; Version = $selectedVersion }
        $selectedOrder.Add($packageId)
    }

    # Iterative instead of recursive traversal to avoid stack overflow. Push in input order so the
    # last selected root is processed first, matching the existing traversal behavior.
    $stack = [System.Collections.Generic.Stack[hashtable]]::new()
    foreach ($packageId in $selectedOrder) {
        $selection = $selectedApplications[$packageId]
        $stack.Push(@{
            PkgId = $selection.PackageId
            Version = $selection.Version
            Depth = 0
            Path = @($selection.PackageId)
        })
    }

    while ($stack.Count -gt 0) {
        $current = $stack.Pop()
        $pkgId = $current.PkgId
        $version = $current.Version
        $depth = $current.Depth
        $path = @($current.Path)
        if ($path.Count -eq 0) {
            $path = @($pkgId)
        }

        if ($selectedApplications.ContainsKey($pkgId)) {
            $selection = $selectedApplications[$pkgId]
            $pkgId = $selection.PackageId
            $version = $selection.Version
        }

        if ($depth -ge $MaxDepth) {
            Write-Warning "Maximum dependency depth reached for package: $pkgId"
            continue
        }

        if ($visited.Contains($pkgId)) { continue }
        $visited.Add($pkgId) | Out-Null

        # Add to the node graph
        if (-not $nodes.ContainsKey($pkgId)) {
            if ($nodes.Count -ge $MaxNodes) {
                throw [System.InvalidOperationException]::new("Dependency graph reached maximum node limit of $MaxNodes.")
            }
            $nodes[$pkgId] = [PSCustomObject]@{
                PackageId    = $pkgId
                Version      = $version
                Dependencies = [System.Collections.Generic.List[string]]::new()
                Dependents  = [System.Collections.Generic.List[string]]::new()
                InstallOrder = -1
                Depth = $depth
            }
        }

        # Cache by normalized identity plus the exact selected version.
        $cacheKey = $pkgId.ToLowerInvariant() + '|' + $version
        if (-not $dependencyCache.ContainsKey($cacheKey)) {
            $depResult = Get-PackageDependencies -PackageId $pkgId -Version $version
            if (-not $depResult.Success) {
                throw "Unable to resolve dependencies for '$pkgId'; refusing to build an incomplete install order."
            }
            $dependencies = @()
            if ($depResult.Dependencies.Count -gt 0) {
                $dependencies = @($depResult.Dependencies)
            }
            $dependencyCache[$cacheKey] = $dependencies
        }

        $dependencies = $dependencyCache[$cacheKey]

        foreach ($depId in $dependencies) {
            $normalizedDep = $depId.Trim()
            if ([string]::IsNullOrWhiteSpace($normalizedDep)) { continue }
            $dependencyVersion = ''
            if ($selectedApplications.ContainsKey($normalizedDep)) {
                $dependencySelection = $selectedApplications[$normalizedDep]
                $normalizedDep = $dependencySelection.PackageId
                $dependencyVersion = $dependencySelection.Version
            }
            if ($normalizedDep.Equals($pkgId, [System.StringComparison]::OrdinalIgnoreCase)) { continue }

            # Check for circular dependencies
            if ($path -contains $normalizedDep) {
                Write-Warning "Circular dependency detected: $(($path + $normalizedDep) -join ' -> ')"
                continue
            }

            if (-not $nodes.ContainsKey($normalizedDep)) {
                if ($nodes.Count -ge $MaxNodes) {
                    throw [System.InvalidOperationException]::new("Dependency graph reached maximum node limit of $MaxNodes.")
                }
                $nodes[$normalizedDep] = [PSCustomObject]@{
                    PackageId    = $normalizedDep
                    Version      = $dependencyVersion
                    Dependencies = [System.Collections.Generic.List[string]]::new()
                    Dependents  = [System.Collections.Generic.List[string]]::new()
                    InstallOrder = -1
                    Depth = $depth + 1
                }
            }

            # Record one dependency relationship regardless of the spelling returned by winget.
            Add-GraphIdentity -Values $nodes[$pkgId].Dependencies -Identity $normalizedDep
            Add-GraphIdentity -Values $nodes[$normalizedDep].Dependents -Identity $pkgId

            # Push dependencies for processing (stack-based, not recursive)
            if (-not $visited.Contains($normalizedDep)) {
                $stack.Push(@{
                    PkgId = $normalizedDep
                    Version = $dependencyVersion
                    Depth = $depth + 1
                    Path = @($path + $normalizedDep)
                })
            }
        }
    }

    $nodes["_packageCount"] = $Applications.Count
    return $nodes
}

function Get-DependencyGraphNodes {
    [CmdletBinding()]
    [OutputType([System.Collections.Hashtable])]
    param([Parameter(Mandatory)]$DependencyGraph)

    $nodes = @{}

    if ($DependencyGraph -is [System.Collections.IDictionary]) {
        foreach ($key in $DependencyGraph.Keys) {
            if ([string]$key -eq '_packageCount') { continue }
            $nodes[[string]$key] = $DependencyGraph[$key]
        }

        return $nodes
    }

    foreach ($property in $DependencyGraph.PSObject.Properties) {
        if ($property.Name -eq '_packageCount') { continue }
        $nodes[$property.Name] = $property.Value
    }

    return $nodes
}

<#
.SYNOPSIS
    Sorts packages in topological order based on dependencies.

.DESCRIPTION
    Performs a topological sort on a dependency graph using Kahn's algorithm. Returns
    install order, detects cycles, and assigns InstallOrder values to each node.

.PARAMETER DependencyGraph
    The dependency graph returned by New-DependencyGraph.
#>
function Get-TopologicalSort {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$DependencyGraph)

    $nodes = Get-DependencyGraphNodes -DependencyGraph $DependencyGraph
    $remainingDependencyCount = @{}
    $dependentsByDependency = @{}

    foreach ($key in $nodes.Keys) {
        $remainingDependencyCount[$key] = 0
        $dependentsByDependency[$key] = [System.Collections.Generic.List[string]]::new()
    }

    foreach ($key in $nodes.Keys) {
        foreach ($dependency in @($nodes[$key].Dependencies)) {
            if ($nodes.ContainsKey($dependency)) {
                $remainingDependencyCount[$key]++
                [void]$dependentsByDependency[$dependency].Add($key)
            }
        }
    }

    $queue = [System.Collections.Generic.Queue[string]]::new()
    foreach ($key in @($nodes.Keys | Sort-Object)) {
        if ($remainingDependencyCount[$key] -eq 0) {
            $queue.Enqueue($key)
        }
    }

    $sorted = [System.Collections.Generic.List[string]]::new()
    $order = 0
    while ($queue.Count -gt 0) {
        $current = $queue.Dequeue()
        $nodes[$current].InstallOrder = $order
        $order++
        [void]$sorted.Add($current)

        foreach ($dependent in @($dependentsByDependency[$current] | Sort-Object)) {
            $remainingDependencyCount[$dependent]--
            if ($remainingDependencyCount[$dependent] -eq 0) {
                $queue.Enqueue($dependent)
            }
        }
    }

    $cycles = [System.Collections.Generic.List[string]]::new()
    if ($sorted.Count -lt $nodes.Count) {
        foreach ($key in @($nodes.Keys | Sort-Object)) {
            if (-not $sorted.Contains($key)) {
                [void]$cycles.Add($key)
            }
        }
    }

    return [PSCustomObject]@{
        InstallOrder = $sorted.ToArray()
        Cycles       = $cycles.ToArray()
        TotalCount   = $nodes.Count
        SortedCount  = $sorted.Count
    }
}

<#
.SYNOPSIS
    Batches applications for parallel installation.

.DESCRIPTION
    Groups applications into batches where each batch contains packages that have no
    remaining dependencies on other packages in the batches. Returns batches in dependency
    order for sequential batch execution while maximizing parallel installs within each batch.

.PARAMETER Applications
    The applications to batch.

.PARAMETER IncludeDependencies
    When set, automatically resolves and includes dependencies in the batching logic.
#>
function Get-ParallelBatches {
    [CmdletBinding()]
    [OutputType([System.Object[]])]
    param(
        [Parameter(Mandatory)][ApplicationInfo[]]$Applications,
        [switch]$IncludeDependencies
    )

    if (-not $IncludeDependencies) {
        $batch = [System.Collections.Generic.List[ApplicationInfo]]::new()
        foreach ($app in $Applications) {
            [void]$batch.Add($app)
        }
        return @([PSCustomObject]@{ Batch = 0; Applications = $batch.ToArray() })
    }

    $graph = New-DependencyGraph -Applications $Applications
    $topo = Get-TopologicalSort -DependencyGraph $graph

    if ($topo.Cycles.Count -gt 0) {
        Write-LogMessage ("Cyclic dependencies detected: " + ($topo.Cycles -join ', ')) -Level Warning
    }

    $nodeKeys = @($topo.InstallOrder + $topo.Cycles | Select-Object -Unique)
    $remainingKeys = @{}
    foreach ($key in $nodeKeys) { $remainingKeys[$key] = $true }

    $nodeMap = Get-DependencyGraphNodes -DependencyGraph $graph

    $appMap = @{}
    foreach ($app in $Applications) {
        $appMap[$app.PackageId] = $app
    }

    $batches = [System.Collections.Generic.List[object]]::new()
    $batchIndex = 0

    while ($remainingKeys.Count -gt 0) {
        $currentBatch = [System.Collections.Generic.List[ApplicationInfo]]::new()
        $satisfiedThisPass = [System.Collections.Generic.List[string]]::new()

        # Judge satisfaction against a snapshot of the remaining set taken at the START of the pass,
        # and defer removals until after the pass. Removing during iteration (C3) let a dependent
        # whose dependency sorts earlier see it already gone and join the SAME batch as its dependency,
        # violating install ordering.
        $remainingSnapshot = @{}
        foreach ($k in $remainingKeys.Keys) { $remainingSnapshot[$k] = $true }

        foreach ($key in @($remainingKeys.Keys | Sort-Object)) {
            $node = $nodeMap[$key]
            $allSatisfied = $true
            foreach ($dep in $node.Dependencies) {
                if ($remainingSnapshot.ContainsKey($dep)) {
                    $allSatisfied = $false
                    break
                }
            }
            if ($allSatisfied) {
                if ($appMap.ContainsKey($key)) {
                    [void]$currentBatch.Add($appMap[$key])
                }
                [void]$satisfiedThisPass.Add($key)
            }
        }

        foreach ($k in $satisfiedThisPass) { [void]$remainingKeys.Remove($k) }

        # Only a pass that satisfied NOTHING is a real deadlock (a dependency cycle). A pass that
        # satisfied only unselected dependency nodes (which we do not install) made progress and
        # must not trigger the fallback: force-adding an arbitrary key there scheduled a dependent
        # (X) before its own dependency (Y) whenever the chain X -> Y -> Z ended in an unselected Z.
        if ($satisfiedThisPass.Count -eq 0 -and $remainingKeys.Count -gt 0) {
            $firstKey = @($remainingKeys.Keys | Sort-Object) | Select-Object -First 1
            if ($appMap.ContainsKey($firstKey)) {
                [void]$currentBatch.Add($appMap[$firstKey])
            }
            [void]$remainingKeys.Remove($firstKey)
        }

        if ($currentBatch.Count -gt 0) {
            [void]$batches.Add([PSCustomObject]@{
                Batch = $batchIndex
                Applications = $currentBatch.ToArray()
                PackageIds = @($currentBatch | ForEach-Object { $_.PackageId })
            })
            $batchIndex++
        }
    }

    return $batches.ToArray()
}

<#
.SYNOPSIS
    Detects circular dependencies in a package collection.

.DESCRIPTION
    Checks if any circular dependencies exist among the provided applications by building
    a dependency graph and performing topological sorting to identify cycles.

.PARAMETER Applications
    The applications to check for cyclic dependencies.
#>
function Test-CyclicDependency {
    [CmdletBinding()]
    param([Parameter(Mandatory)][ApplicationInfo[]]$Applications)

    $graph = New-DependencyGraph -Applications $Applications
    $topo = Get-TopologicalSort -DependencyGraph $graph

    return [PSCustomObject]@{
        HasCycles   = ($topo.Cycles.Count -gt 0)
        CycleNodes  = $topo.Cycles
    }
}
