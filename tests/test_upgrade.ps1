# Regression checks for the DuckDB.NET 2.x dependency upgrade.
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot '..\PaperinikDB.psd1') -Force

$conn = New-DuckDBConnection
try {
    $version = $conn.sql('FROM pragma_version();')
    if (-not $version.library_version) { throw 'pragma_version() returned no version.' }

    $assembly = [DuckDB.NET.Data.DuckDBConnection].Assembly
    foreach ($reference in $assembly.GetReferencedAssemblies() |
        Where-Object { $_.Name -like 'Apache.Arrow*' }) {
        $loaded = [System.Reflection.Assembly]::Load($reference)
        if ($loaded.GetName().Version -ne $reference.Version) {
            throw "Dependency version mismatch for $($reference.Name)."
        }
        # Arrow has its own transitive dependency, Apache.Arrow.Scalars.
        foreach ($transitive in $loaded.GetReferencedAssemblies() |
            Where-Object { $_.Name -like 'Apache.Arrow*' }) {
            [void][System.Reflection.Assembly]::Load($transitive)
        }
    }

    $conn.CreateFunction('upgrade_double', { param([int]$x) $x * 2 }, @([int]), [int])
    $result = $conn.sql('SELECT upgrade_double(21) AS answer')
    if ($result.answer -ne 42) { throw 'Scalar UDF failed after upgrade.' }

    $conn.CreateTableFunction('upgrade_rows', {
        @([pscustomobject]@{ id = 1 }, [pscustomobject]@{ id = 2 })
    }, @{ id = [int] })
    $result = $conn.sql('SELECT COUNT(*) AS n FROM upgrade_rows()')
    if ($result.n -ne 2) { throw 'Table UDF failed after upgrade.' }

    Write-Host "PASS: DuckDB $($version.library_version), dependencies, scalar UDF, and table UDF."
} finally {
    $conn.CloseDB()
}
