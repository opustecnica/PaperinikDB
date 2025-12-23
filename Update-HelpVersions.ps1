# [ ] TODO: Add option for downloading a specific version.

[CmdletBinding()]
param(
    [switch]$Force
)

<#
.SYNOPSIS
    Updates VERSION and DATE in all help blocks to match the ModuleVersion from the .psd1 file.

.DESCRIPTION
    This script reads the ModuleVersion from PaperinikDB.psd1, gets the current date,
    and updates all VERSION: and DATE: entries in .NOTES sections of .ps1 files.
    It also adds the previous version to the RELEASES section if not already present.

.PARAMETER Force
    If specified, forces update even if versions match.

.EXAMPLE
    .\Update-HelpVersions.ps1

    Updates all help blocks with the current module version and date.

.NOTES
    This script should be run whenever the ModuleVersion in the .psd1 file is updated.
#>

# Get the module version from psd1
$psd1Path = Join-Path $PSScriptRoot 'PaperinikDB.psd1'
if (-not (Test-Path $psd1Path)) {
    throw "Could not find $psd1Path"
}

$psd1Content = Get-Content $psd1Path -Raw
$versionMatch = [regex]::Match($psd1Content, "ModuleVersion\s*=\s*'([^']+)'")
if (-not $versionMatch.Success) {
    throw "Could not find ModuleVersion in $psd1Path"
}

$newVersion = $versionMatch.Groups[1].Value.Trim()
Write-Verbose "New version from psd1: $newVersion"

# Get current date using the API as per instructions
try {
    $Url = 'http://worldclockapi.com/api/json/est/now'
    $Response = Invoke-RestMethod -Uri $Url -Method Get
    $CurrentDate = $Response.currentDateTime
} catch {
    # Fallback to current date if API fails
    $CurrentDate = Get-Date -Format 'yyyy-MM-dd'
    Write-Warning "Could not get date from API, using local date: $CurrentDate"
}

Write-Verbose "Current date: $CurrentDate"

# Find all .ps1 files in the module (exclude tests and this script)
$ps1Files = Get-ChildItem -Path $PSScriptRoot -Recurse -Filter *.ps1 |
    Where-Object {
        $_.FullName -notlike '*test*' -and
        $_.Name -ne 'Update-HelpVersions.ps1'
    }

Write-Verbose "Found $($ps1Files.Count) .ps1 files to process"

foreach ($file in $ps1Files) {
    Write-Verbose "Processing $($file.FullName)"
    $content = Get-Content $file.FullName -Raw
    $updated = $false

    # Use regex to find .NOTES sections within comment blocks
    $notesPattern = '(?s)\.NOTES\s*\n(.*?)(?=\n\s*\n|\n\s*#>)'
    $matches = [regex]::Matches($content, $notesPattern)

    foreach ($match in $matches) {
        $notesBlock = $match.Groups[1].Value
        $originalNotes = $notesBlock

        # Extract current version
        $versionLine = [regex]::Match($notesBlock, 'VERSION:\s*([^\n\r]+)')
        if ($versionLine.Success) {
            $oldVersion = $versionLine.Groups[1].Value.Trim()
            Write-Verbose "Found VERSION: $oldVersion in $($file.Name)"

            if ($Force -or ($oldVersion -ne $newVersion)) {
                # Update VERSION
                $notesBlock = $notesBlock -replace 'VERSION:\s*[^\n\r]+', "VERSION: $newVersion"

                # Update DATE
                $notesBlock = $notesBlock -replace 'DATE:\s*[^\n\r]+', "DATE: $CurrentDate"

                # Check if we need to add to RELEASES
                if ($oldVersion -ne $newVersion -and $notesBlock -notmatch [regex]::Escape("$oldVersion -")) {
                    # Find RELEASES section
                    $releasesMatch = [regex]::Match($notesBlock, 'RELEASES:\s*\n(.*?)(?=\n\s*\n|$)')
                    if ($releasesMatch.Success) {
                        $releasesContent = $releasesMatch.Groups[1].Value
                        $newReleaseEntry = "$oldVersion - Updated on $CurrentDate`n"
                        $notesBlock = $notesBlock -replace 'RELEASES:\s*\n.*?(?=\n\s*\n|$)', "RELEASES:`n$newReleaseEntry$releasesContent"
                    }
                }

                $updated = $true
            }
        }

        # Replace the notes block in content
        if ($notesBlock -ne $originalNotes) {
            $content = $content -replace [regex]::Escape($originalNotes), $notesBlock
        }
    }

    if ($updated) {
        Set-Content -Path $file.FullName -Value $content -Encoding UTF8
        Write-Host "Updated $($file.Name)"
    } else {
        Write-Verbose "No updates needed for $($file.Name)"
    }
}

Write-Host "Help version update complete. All VERSION references set to $newVersion and DATE to $CurrentDate."