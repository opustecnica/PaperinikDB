<#
.SYNOPSIS
Upgrades DuckDB.NET assemblies to the latest stable (non-beta) version.

.DESCRIPTION
This script downloads and installs the latest stable versions of DuckDB.NET.Data
and DuckDB.NET.Bindings NuGet packages. It organizes assemblies into subdirectories:
- lib/core     - Native DuckDB library (duckdb.dll)
- lib/net6     - .NET 6.0 managed assemblies
- lib/net8     - .NET 8.0 managed assemblies (required for UDF support)
- lib/net10    - .NET 10.0 managed assemblies (required for UDF support)

The script also compiles the C# wrapper classes (ScalarFunctionWrapper, TableFunctionWrapper)
to DLLs for faster module loading.

.PARAMETER Force
Forces re-download even if assemblies already exist.

.PARAMETER SkipCompile
Skips compilation of wrapper DLLs.

.PARAMETER Framework
Selects the wrapper compilation target without prompting (net6, net8, or net10).

.EXAMPLE
.\Upgrade-DuckDBAssemblies.ps1
Downloads and installs the latest stable DuckDB.NET assemblies.

.EXAMPLE
.\Upgrade-DuckDBAssemblies.ps1 -Force
Forces re-download of all assemblies.

.NOTES
Run this script in a FRESH PowerShell session (no PaperinikDB module loaded).
Requires internet access to download from NuGet.
#>

param(
    [switch]$Force,
    [switch]$SkipCompile,
    [ValidateSet('net6', 'net8', 'net10')]
    [string]$Framework
)

$ErrorActionPreference = 'Stop'

# Get script location
$scriptPath = $PSScriptRoot
if (-not $scriptPath) {
    $scriptPath = Split-Path -Parent $MyInvocation.MyCommand.Path
}

$libPath = Join-Path $scriptPath 'lib'
$corePath = Join-Path $libPath 'core'
$net6Path = Join-Path $libPath 'net6'
$net8Path = Join-Path $libPath 'net8'
$net10Path = Join-Path $libPath 'net10'
$tempPath = Join-Path $libPath 'temp'

Write-Host '=== DuckDB.NET Assembly Upgrade Tool ===' -ForegroundColor Cyan
Write-Host "Library path: $libPath"

#region Helper Functions

function Get-LatestNuGetVersion {
    param(
        [string]$PackageId
    )
    
    Write-Host "  Checking latest stable version for $PackageId..." -ForegroundColor Gray
    
    $url = "https://api.nuget.org/v3-flatcontainer/$($PackageId.ToLower())/index.json"
    
    try {
        $response = Invoke-RestMethod -Uri $url -ErrorAction Stop
        
        # Filter out pre-release versions (contain -, alpha, beta, rc, preview)
        $stableVersions = $response.versions | Where-Object {
            $_ -notmatch '[-]|alpha|beta|rc|preview'
        }
        
        if ($stableVersions.Count -eq 0) {
            Write-Warning "No stable versions found for $PackageId"
            return $null
        }
        
        # Get the latest stable version (last in sorted list)
        $latestVersion = $stableVersions | Sort-Object { [Version]($_ -replace '[^0-9.]', '') } | Select-Object -Last 1
        
        Write-Host "  Latest stable version: $latestVersion" -ForegroundColor Green
        return $latestVersion
    } catch {
        Write-Warning "Failed to check NuGet for $PackageId : $_"
        return $null
    }
}

function Get-NuGetPackage {
    param(
        [string]$PackageId,
        [string]$Version,
        [string]$OutputPath
    )
    
    $packageUrl = "https://api.nuget.org/v3-flatcontainer/$($PackageId.ToLower())/$Version/$($PackageId.ToLower()).$Version.nupkg"
    $nupkgPath = Join-Path $OutputPath "$PackageId.$Version.nupkg"
    $extractPath = Join-Path $OutputPath $PackageId
    
    Write-Host "  Downloading $PackageId v$Version..." -ForegroundColor Gray
    
    # Download
    Invoke-WebRequest -Uri $packageUrl -OutFile $nupkgPath -ErrorAction Stop
    
    # Extract
    if (Test-Path $extractPath) {
        Remove-Item $extractPath -Recurse -Force
    }
    
    Expand-Archive -Path $nupkgPath -DestinationPath $extractPath -Force
    
    return $extractPath
}

function Copy-AssemblyFile {
    param([string]$Source, [string]$Destination)

    $target = Join-Path $Destination (Split-Path $Source -Leaf)
    # An unchanged DLL may already be loaded in another PowerShell process.
    if ((Test-Path $target) -and
        (Get-FileHash $Source).Hash -eq (Get-FileHash $target).Hash) {
        return
    }
    try {
        Copy-Item -LiteralPath $Source -Destination $target -Force -ErrorAction Stop
    } catch {
        throw "Could not install '$target'. Close PowerShell sessions using PaperinikDB and retry from a fresh session. $($_.Exception.Message)"
    }
}

function Get-CompatibleFramework {
    param([string[]]$Candidates, [int]$RuntimeMajor)

    # Prefer modern .NET assets, then compatible .NET Standard assets.
    $Candidates | Where-Object {
        ($_ -match '^net(\d+)(?:\.0)?$' -and [int]$Matches[1] -le $RuntimeMajor) -or
        ($_ -match '^(?:netstandard|\.NETStandard)(2\.[01])$')
    } | Sort-Object {
        if ($_ -match '^net(\d+)(?:\.0)?$') { 100 + [int]$Matches[1] }
        else { [double]($_ -replace '^(?:netstandard|\.NETStandard)', '') }
    } -Descending | Select-Object -First 1
}

function Install-PackageDependencies {
    param(
        [string]$PackagePath,
        [string]$Destination,
        [int]$RuntimeMajor,
        [hashtable]$Installed
    )

    $nuspecFile = Get-ChildItem -Path $PackagePath -Filter '*.nuspec' | Select-Object -First 1
    if (-not $nuspecFile) { throw "No NuGet manifest found in $PackagePath" }
    [xml]$nuspec = Get-Content $nuspecFile.FullName -Raw
    $dependenciesNode = $nuspec.SelectSingleNode("/*[local-name()='package']/*[local-name()='metadata']/*[local-name()='dependencies']")
    if (-not $dependenciesNode) { return }

    $groups = @($dependenciesNode.SelectNodes("*[local-name()='group']"))
    if ($groups.Count -gt 0) {
        $groupFramework = Get-CompatibleFramework -Candidates @($groups | ForEach-Object { $_.GetAttribute('targetFramework') }) -RuntimeMajor $RuntimeMajor
        if (-not $groupFramework) { throw "No compatible dependency group in $($nuspecFile.Name) for .NET $RuntimeMajor" }
        $group = $groups | Where-Object { $_.GetAttribute('targetFramework') -eq $groupFramework } | Select-Object -First 1
        $dependencies = @($group.SelectNodes("*[local-name()='dependency']"))
    } else {
        $dependencies = @($dependenciesNode.SelectNodes("*[local-name()='dependency']"))
    }

    foreach ($dependency in $dependencies) {
        $id = $dependency.GetAttribute('id')
        $versionSpec = $dependency.GetAttribute('version')
        # NuGet bare versions are minimum versions; ranges use their inclusive lower bound.
        # Reject floating/exclusive ranges rather than silently selecting an invalid version.
        if ($versionSpec -notmatch '^(?:\[)?(\d+\.\d+\.\d+(?:\.\d+)?)(?:$|\]$|,\s*[^)]*[\])]$)') {
            throw "Unsupported dependency version '$versionSpec' for $id"
        }
        $version = $Matches[1]
        if ($Installed.ContainsKey($id)) {
            if ([version]$Installed[$id] -lt [version]$version) {
                throw "Conflicting dependency versions for $id. Requires $version but installed $($Installed[$id])."
            }
            continue
        }

        $dependencyPath = Get-NuGetPackage -PackageId $id -Version $version -OutputPath $tempPath
        $assetDirectories = @(Get-ChildItem (Join-Path $dependencyPath 'lib') -Directory -ErrorAction SilentlyContinue)
        $assetFramework = Get-CompatibleFramework -Candidates @($assetDirectories.Name) -RuntimeMajor $RuntimeMajor
        if (-not $assetFramework) { throw "No compatible managed assets for $id $version on .NET $RuntimeMajor" }

        # Install transitive dependencies before the assembly that references them.
        $Installed[$id] = $version
        Install-PackageDependencies -PackagePath $dependencyPath -Destination $Destination -RuntimeMajor $RuntimeMajor -Installed $Installed
        Get-ChildItem (Join-Path $dependencyPath "lib\$assetFramework") -Filter '*.dll' |
            ForEach-Object { Copy-AssemblyFile -Source $_.FullName -Destination $Destination }
        Write-Host "  Installed: $id $version ($assetFramework) -> $Destination"
    }
}

#endregion

#region Create Directory Structure

try {
Write-Host "`nCreating directory structure..." -ForegroundColor Yellow

foreach ($dir in @($corePath, $net6Path, $net8Path, $net10Path, $tempPath)) {
    if (-not (Test-Path $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        Write-Host "  Created: $dir"
    }
}

#endregion

#region Download Packages

Write-Host "`nChecking for latest versions..." -ForegroundColor Yellow

$dataVersion = Get-LatestNuGetVersion -PackageId 'DuckDB.NET.Data.Full'
$bindingsVersion = Get-LatestNuGetVersion -PackageId 'DuckDB.NET.Bindings.Full'

if (-not $dataVersion -or -not $bindingsVersion) {
    throw 'Failed to determine latest versions. Check your internet connection.'
}

if ($dataVersion -ne $bindingsVersion) {
    throw "DuckDB.NET.Data.Full ($dataVersion) and DuckDB.NET.Bindings.Full ($bindingsVersion) must be upgraded together to matching versions."
}

Write-Host "`nDownloading packages..." -ForegroundColor Yellow

$dataPath = Get-NuGetPackage -PackageId 'DuckDB.NET.Data.Full' -Version $dataVersion -OutputPath $tempPath
$bindingsPath = Get-NuGetPackage -PackageId 'DuckDB.NET.Bindings.Full' -Version $bindingsVersion -OutputPath $tempPath

Write-Host '  Downloaded successfully!' -ForegroundColor Green

#endregion

#region Install Assemblies

Write-Host "`nInstalling assemblies..." -ForegroundColor Yellow

# Install native library to core
$nativePattern = Join-Path $bindingsPath 'runtimes\win-x64\native\duckdb.dll'
if (Test-Path $nativePattern) {
    Copy-AssemblyFile -Source $nativePattern -Destination $corePath
    Write-Host '  Installed: duckdb.dll -> lib/core'
}

# Install .NET 6.0 assemblies
$net6DataDll = Join-Path $dataPath 'lib\net6.0\DuckDB.NET.Data.dll'
$net6BindingsDll = Join-Path $bindingsPath 'lib\net6.0\DuckDB.NET.Bindings.dll'

if (Test-Path $net6DataDll) {
    Copy-AssemblyFile -Source $net6DataDll -Destination $net6Path
    Write-Host '  Installed: DuckDB.NET.Data.dll -> lib/net6'
}
if (Test-Path $net6BindingsDll) {
    Copy-AssemblyFile -Source $net6BindingsDll -Destination $net6Path
    Write-Host '  Installed: DuckDB.NET.Bindings.dll -> lib/net6'
}

# Install .NET 8.0 assemblies
$net8DataDll = Join-Path $dataPath 'lib\net8.0\DuckDB.NET.Data.dll'
$net8BindingsDll = Join-Path $bindingsPath 'lib\net8.0\DuckDB.NET.Bindings.dll'

if (Test-Path $net8DataDll) {
    Copy-AssemblyFile -Source $net8DataDll -Destination $net8Path
    Write-Host '  Installed: DuckDB.NET.Data.dll -> lib/net8'
}
if (Test-Path $net8BindingsDll) {
    Copy-AssemblyFile -Source $net8BindingsDll -Destination $net8Path
    Write-Host '  Installed: DuckDB.NET.Bindings.dll -> lib/net8'
}

# Install .NET 10.0 assemblies
$net10DataDll = Join-Path $dataPath 'lib\net10.0\DuckDB.NET.Data.dll'
$net10BindingsDll = Join-Path $bindingsPath 'lib\net10.0\DuckDB.NET.Bindings.dll'

if (Test-Path $net10DataDll) {
    Copy-AssemblyFile -Source $net10DataDll -Destination $net10Path
    Write-Host '  Installed: DuckDB.NET.Data.dll -> lib/net10'
}
if (Test-Path $net10BindingsDll) {
    Copy-AssemblyFile -Source $net10BindingsDll -Destination $net10Path
    Write-Host '  Installed: DuckDB.NET.Bindings.dll -> lib/net10'
}

# Read NuGet manifests rather than hard-coding dependency versions. DuckDB.NET 2.x
# requires Apache.Arrow, which itself requires Apache.Arrow.Scalars.
foreach ($target in @(
    @{ Path = $net6Path; Major = 6; Source = $net6DataDll }
    @{ Path = $net8Path; Major = 8; Source = $net8DataDll }
    @{ Path = $net10Path; Major = 10; Source = $net10DataDll }
)) {
    if (Test-Path $target.Source) {
        $installed = @{
            'DuckDB.NET.Data.Full' = $dataVersion
            'DuckDB.NET.Bindings.Full' = $bindingsVersion
        }
        Install-PackageDependencies -PackagePath $dataPath -Destination $target.Path -RuntimeMajor $target.Major -Installed $installed
        Install-PackageDependencies -PackagePath $bindingsPath -Destination $target.Path -RuntimeMajor $target.Major -Installed $installed
    }
}

# Also copy to lib root for backward compatibility (may fail if files are locked)
try {
    Get-ChildItem $net8Path -Filter '*.dll' |
        Where-Object { $_.Name -notlike 'PaperinikDB.*' } |
        ForEach-Object { Copy-AssemblyFile -Source $_.FullName -Destination $libPath }
    Copy-AssemblyFile -Source (Join-Path $corePath 'duckdb.dll') -Destination $libPath
    Write-Host '  Installed: Backward-compatible copies -> lib/'
} catch {
    Write-Warning 'Could not update lib/ root (files may be locked). Run in a fresh PowerShell session.'
}

#endregion

#region Compile Wrapper DLLs

$compiledFramework = $null

if (-not $SkipCompile) {
    Write-Host "`nDetecting available .NET runtimes for compilation..." -ForegroundColor Yellow

    # Map framework folder names to their .NET major version numbers
    $frameworkVersionMap = [ordered]@{
        'net6'  = 6
        'net8'  = 8
        'net10' = 10
    }

    # Find which lib/netX directories contain downloaded DuckDB assemblies
    $availableFrameworks = [ordered]@{}
    foreach ($fw in $frameworkVersionMap.Keys) {
        $fwPath = Join-Path $libPath $fw
        if (Test-Path (Join-Path $fwPath 'DuckDB.NET.Data.dll')) {
            $availableFrameworks[$fw] = $fwPath
            Write-Host "  Found assemblies: lib/$fw" -ForegroundColor Gray
        }
    }

    if ($availableFrameworks.Count -eq 0) {
        Write-Warning 'No DuckDB assemblies found in lib/net* directories. Skipping compilation.'
    } else {
        # Only frameworks whose major version <= current PS .NET runtime can be loaded by Add-Type
        $currentRuntimeMajor = [System.Environment]::Version.Major
        Write-Host "  Current PowerShell .NET runtime: $currentRuntimeMajor" -ForegroundColor Gray

        $viableTargets = [ordered]@{}
        foreach ($fw in $availableFrameworks.Keys) {
            if ($frameworkVersionMap[$fw] -le $currentRuntimeMajor) {
                $viableTargets[$fw] = $availableFrameworks[$fw]
            }
        }

        if ($viableTargets.Count -eq 0) {
            Write-Warning "No downloaded assemblies are compatible with the current .NET $currentRuntimeMajor runtime. Skipping compilation."
        } else {
            # Choose compilation target
            $orderedKeys = @($viableTargets.Keys)
            $chosenFramework = $null
            $chosenPath = $null

            if ($Framework) {
                if (-not $viableTargets.Contains($Framework)) {
                    throw "Framework '$Framework' is unavailable or incompatible with .NET $currentRuntimeMajor."
                }
                $chosenFramework = $Framework
                $chosenPath = $viableTargets[$Framework]
            } elseif ($viableTargets.Count -eq 1) {
                $chosenFramework = $orderedKeys[0]
                $chosenPath = $viableTargets[$chosenFramework]
                Write-Host "  Using runtime: $chosenFramework" -ForegroundColor Green
            } else {
                Write-Host ''
                Write-Host 'Multiple .NET runtimes are available for compilation:' -ForegroundColor Cyan
                for ($i = 0; $i -lt $orderedKeys.Count; $i++) {
                    Write-Host "  [$($i + 1)] $($orderedKeys[$i])" -ForegroundColor White
                }

                $choice = 0
                do {
                    $userInput = Read-Host "Choose a runtime to compile wrapper DLLs for (1-$($viableTargets.Count))"
                    if ([int]::TryParse($userInput, [ref]$choice)) {
                        if ($choice -lt 1 -or $choice -gt $viableTargets.Count) {
                            Write-Host "  Please enter a number between 1 and $($viableTargets.Count)" -ForegroundColor Yellow
                            $choice = 0
                        }
                    } else {
                        Write-Host '  Please enter a valid number' -ForegroundColor Yellow
                        $choice = 0
                    }
                } while ($choice -lt 1)

                $chosenFramework = $orderedKeys[$choice - 1]
                $chosenPath = $viableTargets[$chosenFramework]
                Write-Host "  Selected: $chosenFramework" -ForegroundColor Green
            }

            Write-Host "`nCompiling wrapper DLLs for $chosenFramework..." -ForegroundColor Yellow

            # Load the assemblies for the chosen framework
            Get-ChildItem $chosenPath -Filter '*.dll' |
                Where-Object { $_.Name -notlike 'DuckDB.*' -and $_.Name -notlike 'PaperinikDB.*' } |
                Sort-Object { if ($_.Name -eq 'Apache.Arrow.Scalars.dll') { 0 } else { 1 } } |
                ForEach-Object { Add-Type -Path $_.FullName -ErrorAction Stop }
            Add-Type -Path (Join-Path $chosenPath 'DuckDB.NET.Bindings.dll')
            Add-Type -Path (Join-Path $chosenPath 'DuckDB.NET.Data.dll')

            # Load wrapper source code from .cs files
            $csPath = Join-Path $scriptPath 'cs'
            $ScalarFunctionWrapperCode = Get-Content -Path (Join-Path $csPath 'ScalarFunctionWrapper.cs') -Raw
            $TableFunctionWrapperCode = Get-Content -Path (Join-Path $csPath 'TableFunctionWrapper.cs') -Raw

            # Get referenced assemblies
            $duckDbDataAssembly = [DuckDB.NET.Data.DuckDBConnection].Assembly
            $duckDbBindingsAssembly = [DuckDB.NET.Native.NativeMethods].Assembly

            $referencedAssemblies = @(
                [System.Management.Automation.PSObject].Assembly.Location,
                [System.Object].Assembly.Location,
                [System.Collections.Generic.List[object]].Assembly.Location,
                [System.Collections.Generic.IList[object]].Assembly.Location,
                [System.Runtime.CompilerServices.DynamicAttribute].Assembly.Location,
                [Microsoft.CSharp.RuntimeBinder.Binder].Assembly.Location,
                $duckDbDataAssembly.Location,
                $duckDbBindingsAssembly.Location
            ) | Select-Object -Unique

            # Compile ScalarFunctionWrapper
            $scalarDllPath = Join-Path $tempPath 'PaperinikDB.ScalarFunctionWrapper.dll'
            try {
                Add-Type -TypeDefinition $ScalarFunctionWrapperCode `
                    -ReferencedAssemblies $referencedAssemblies `
                    -OutputAssembly $scalarDllPath `
                    -IgnoreWarnings `
                    -ErrorAction Stop
                Copy-AssemblyFile -Source $scalarDllPath -Destination $chosenPath
                Write-Host "  Compiled: PaperinikDB.ScalarFunctionWrapper.dll -> lib/$chosenFramework" -ForegroundColor Green
            } catch {
                throw "Failed to compile ScalarFunctionWrapper: $_"
            }

            # Compile TableFunctionWrapper
            $tableDllPath = Join-Path $tempPath 'PaperinikDB.TableFunctionWrapper.dll'
            try {
                Add-Type -TypeDefinition $TableFunctionWrapperCode `
                    -ReferencedAssemblies $referencedAssemblies `
                    -OutputAssembly $tableDllPath `
                    -IgnoreWarnings `
                    -ErrorAction Stop
                Copy-AssemblyFile -Source $tableDllPath -Destination $chosenPath
                Write-Host "  Compiled: PaperinikDB.TableFunctionWrapper.dll -> lib/$chosenFramework" -ForegroundColor Green
            } catch {
                throw "Failed to compile TableFunctionWrapper: $_"
            }

            $compiledFramework = $chosenFramework
        }
    }
}

#endregion

#region Cleanup

Write-Host "`nCleaning up..." -ForegroundColor Yellow
Remove-Item $tempPath -Recurse -Force -ErrorAction SilentlyContinue
Write-Host '  Removed temporary files'

#endregion

#region Summary

Write-Host "`n=== Upgrade Complete! ===" -ForegroundColor Green
Write-Host ''
Write-Host 'Installed versions:' -ForegroundColor Yellow
Write-Host "  DuckDB.NET.Data: $dataVersion"
Write-Host "  DuckDB.NET.Bindings: $bindingsVersion"
Write-Host ''
Write-Host 'Directory structure:' -ForegroundColor Yellow
Write-Host '  lib/core   - Native DuckDB library'
Write-Host '  lib/net6   - .NET 6.0 assemblies'
Write-Host '  lib/net8   - .NET 8.0 assemblies'
Write-Host '  lib/net10  - .NET 10.0 assemblies'
if ($compiledFramework) {
    Write-Host "  Wrapper DLLs compiled to: lib/$compiledFramework" -ForegroundColor Green
}
Write-Host ''
Write-Host 'To verify, run in a new PowerShell session:' -ForegroundColor Yellow
Write-Host '  Import-Module PaperinikDB -Force'
Write-Host '  $conn = New-DuckDBConnection'
Write-Host '  $conn.CreateFunction("test", { param($x) $x * 2 }, @([int]), [int])'
Write-Host '  $conn.sql("SELECT test(21)")'

#endregion

} finally {
    # Also clean up downloads and temporary compilation outputs on failure.
    if (Test-Path $tempPath) {
        Remove-Item $tempPath -Recurse -Force -ErrorAction SilentlyContinue
    }
}
