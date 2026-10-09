<#
.SYNOPSIS
    Extracts the winget package ids a package depends on from `winget show` output.
.DESCRIPTION
    Real output nests the ids two levels down and annotates them with a version constraint:

        Installer:
          Dependencies:
            - Package Dependencies:
                Microsoft.UI.Xaml.2.8 [>= 8.2306.22001.0]

    Only the "Package Dependencies" section holds winget packages (Windows Features, Windows
    Libraries and External Dependencies are not installable through winget), the "[>= ...]"
    constraint is not part of the id, and the block ends at the next key that is indented no
    deeper than the "Dependencies:" heading. The older flat/inline forms are still understood.
    Anything that is not shaped like a package id is dropped.
#>
function ConvertFrom-WinGetDependencyOutput {
    [CmdletBinding()]
    param([AllowEmptyString()][string]$Output)

    $dependencies = [System.Collections.Generic.List[string]]::new()
    if ([string]::IsNullOrWhiteSpace($Output)) {
        return $dependencies.ToArray()
    }

    function Add-DependencyValue {
        param([string]$Value)

        $cleanValue = $Value.Trim() -replace '^[\-\*]\s*', ''
        if ([string]::IsNullOrWhiteSpace($cleanValue) -or $cleanValue -match '^(?i:none|no dependencies)$') {
            return
        }

        foreach ($part in $cleanValue -split '[,;]') {
            # "Foo.Bar [>= 1.2.3]" -> "Foo.Bar"
            $dependency = ($part -replace '\s*\[.*$', '').Trim()
            if ((Test-WinGetPackageIdFormat -PackageId $dependency) -and -not $dependencies.Contains($dependency)) {
                $dependencies.Add($dependency)
            }
        }
    }

    $inDependencyBlock = $false
    $blockIndent = 0
    $section = $null      # $null until a "- Xxx:" sub-heading is seen (legacy flat lists have none)
    foreach ($line in ($Output -split "`r?`n")) {
        $trimmed = $line.Trim()
        $indent = $line.Length - $line.TrimStart().Length

        if (-not $inDependencyBlock) {
            if ($trimmed -match '^Dependencies:\s*(.*)$') {
                $inDependencyBlock = $true
                $blockIndent = $indent
                $section = $null
                Add-DependencyValue -Value $matches[1]
            }
            continue
        }

        if ([string]::IsNullOrWhiteSpace($trimmed)) {
            continue
        }

        # A sibling (or shallower) key such as "Installer Url:" ends the block.
        if ($indent -le $blockIndent) {
            break
        }

        $headingText = $trimmed -replace '^[\-\*]\s*', ''
        if ($headingText -match '^(?<name>[A-Za-z][A-Za-z ]{0,40}):\s*$') {
            $section = $Matches['name']
            continue
        }

        if ($null -ne $section -and $section -notmatch '^(?i:Package Dependencies)$') {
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

    # Performance: use strongly typed collections
    $nodes = [System.Collections.Generic.Dictionary[string, object]]::new()
    $visited = [System.Collections.Generic.HashSet[string]]::new()
    $dependencyCache = [System.Collections.Generic.Dictionary[string, string[]]]::new()

    # Iterative instead of recursive traversal to avoid stack overflow
    $stack = [System.Collections.Generic.Stack[hashtable]]::new()

    foreach ($app in $Applications) {
        if ($nodes.Count -ge $MaxNodes) {
            Write-Warning "Dependency graph reached maximum node limit of $MaxNodes"
            break
        }

        $stack.Push(@{
            PkgId = $app.PackageId
            Version = if ($app.DesiredVersion) { $app.DesiredVersion } else { "" }
            Depth = 0
            Path = @($app.PackageId)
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

        if ($depth -ge $MaxDepth) {
            Write-Warning "Maximum dependency depth reached for package: $pkgId"
            continue
        }

        if ($visited.Contains($pkgId)) { continue }
        $visited.Add($pkgId) | Out-Null

        # Add to the node graph
        if (-not $nodes.ContainsKey($pkgId)) {
            $nodes[$pkgId] = [PSCustomObject]@{
                PackageId    = $pkgId
                Version     = $version
                Dependencies = [System.Collections.Generic.List[string]]::new()
                Dependents  = [System.Collections.Generic.List[string]]::new()
                InstallOrder = -1
                Depth = $depth
            }
        }

        # Use the cache to fetch dependencies
        $cacheKey = "$pkgId|$version"
        if (-not $dependencyCache.ContainsKey($cacheKey)) {
            $depResult = Get-PackageDependencies -PackageId $pkgId -Version $version
            $dependencies = @()
            if ($depResult.Success -and $depResult.Dependencies.Count -gt 0) {
                $dependencies = @($depResult.Dependencies)
            }
            $dependencyCache[$cacheKey] = $dependencies
        }

        $dependencies = $dependencyCache[$cacheKey]

        foreach ($depId in $dependencies) {
            $normalizedDep = $depId.Trim()
            if ([string]::IsNullOrWhiteSpace($normalizedDep)) { continue }
            if ($normalizedDep -eq $pkgId) { continue }

            # Check for circular dependencies
            if ($path -contains $normalizedDep) {
                Write-Warning "Circular dependency detected: $(($path + $normalizedDep) -join ' -> ')"
                continue
            }

            if (-not $nodes.ContainsKey($normalizedDep)) {
                $nodes[$normalizedDep] = [PSCustomObject]@{
                    PackageId    = $normalizedDep
                    Version     = ""
                    Dependencies = [System.Collections.Generic.List[string]]::new()
                    Dependents  = [System.Collections.Generic.List[string]]::new()
                    InstallOrder = -1
                    Depth = $depth + 1
                }
            }

            # Record the dependency relationship
            if (-not $nodes[$pkgId].Dependencies.Contains($normalizedDep)) {
                $nodes[$pkgId].Dependencies.Add($normalizedDep)
            }
            if (-not $nodes[$normalizedDep].Dependents.Contains($pkgId)) {
                $nodes[$normalizedDep].Dependents.Add($pkgId)
            }

            # Push dependencies for processing (stack-based, not recursive)
            if (-not $visited.Contains($normalizedDep)) {
                $stack.Push(@{
                    PkgId = $normalizedDep
                    Version = ""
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
