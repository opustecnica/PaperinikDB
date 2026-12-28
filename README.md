# PaperinikDB

[![PowerShell Gallery](https://img.shields.io/powershellgallery/v/PaperinikDB)](https://www.powershellgallery.com/packages/PaperinikDB)
[![License](https://img.shields.io/github/license/OpusTecnica/PaperinikDB)](https://github.com/OpusTecnica/PaperinikDB/LICENSE)

<p align="center">
  <img src="https://github.com/opustecnica/PaperinikDB/blob/2e3b209ac64e4c8fdda70c27a4411c3b97b82378/paperinikintera.png" alt="PaperinikDB Logo" width="200">
</p>

A powerful PowerShell module that provides seamless integration with [DuckDB](https://duckdb.org/), the fast analytical database. PaperinikDB enables you to work with DuckDB databases directly from PowerShell, supporting both in-memory and file-based databases with full SQL capabilities.

## Features

- **Full DuckDB Integration**: Access all DuckDB features through PowerShell
- **User-Defined Functions**: Create custom scalar and table-valued functions in PowerShell
- **Flexible Connections**: Support for in-memory, file-based, and MotherDuck databases
- **Advanced Configuration**: Fine-tune performance with threads, memory limits, and access modes
- **PowerShell Pipeline**: Native integration with PowerShell's object pipeline
- **Comprehensive Testing**: Full test suite ensuring reliability

## Quick Start

### Installation

```powershell
# Install from PowerShell Gallery
Install-Module -Name PaperinikDB

# Or clone and import locally
git clone https://github.com/OpusTecnica/PaperinikDB.git
cd PaperinikDB

# First, upgrade to the latest DuckDB assemblies
.\Upgrade-DuckDBAssemblies.ps1

# Then import the module
Import-Module .\PaperinikDB.psd1
```

### Basic Usage

```powershell
# Create an in-memory database connection
$conn = New-DuckDBConnection

# Run a simple query
$result = $conn.sql("SELECT 'Hello, DuckDB!' as greeting")
$result.greeting  # Output: Hello, DuckDB!

# Work with data
$conn.sql("CREATE TABLE users (id INTEGER, name VARCHAR)")
$conn.sql("INSERT INTO users VALUES (1, 'Alice'), (2, 'Bob')")
$users = $conn.sql("SELECT * FROM users")
$users | Format-Table

# Clean up
$conn.CloseDB()
```

## API Reference

### New-DuckDBConnection

Creates a new DuckDB database connection with extensive configuration options.

#### Parameters

- `Path` (string): Database file path. Use `:memory:` for in-memory databases (default)
- `AccessMode` (string): Database access mode - `READ_WRITE` (default) or `READ_ONLY`
- `Threads` (int): Maximum number of threads for query execution
- `MemoryLimit` (string): Memory limit (e.g., "512MB", "2GB")
- `TempDirectory` (string): Directory for temporary files
- `SharedCache` (switch): Enable shared cache for in-memory databases
- `MotherDuckToken` (string): Authentication token for MotherDuck databases
- `AdditionalOptions` (hashtable): Custom DuckDB configuration options

#### Examples

```powershell
# In-memory database with performance tuning
$conn = New-DuckDBConnection -Threads 4 -MemoryLimit "1GB"

# File-based database
$conn = New-DuckDBConnection -Path "C:\Data\analytics.duckdb"

# Read-only database
$conn = New-DuckDBConnection -Path "data.duckdb" -AccessMode READ_ONLY

# MotherDuck connection
$conn = New-DuckDBConnection -Path "my_database" -MotherDuckToken "your_token_here"
```

### Connection Methods

Once you have a connection, you can use these methods:

#### .sql(query)

Execute SQL queries and return results as PowerShell objects.

```powershell
# Simple query
$result = $conn.sql("SELECT COUNT(*) as total FROM users")

# Complex query with CTE
$data = $conn.sql(@"
    WITH sales_summary AS (
        SELECT product, SUM(amount) as total
        FROM sales
        GROUP BY product
    )
    SELECT * FROM sales_summary
    ORDER BY total DESC
"@)

# Pipeline integration
$conn.sql("SELECT * FROM products WHERE price > 100") |
    Where-Object { $_.category -eq 'Electronics' } |
    Sort-Object price -Descending
```

#### .CreateFunction(name, scriptBlock, parameterTypes, returnType)

Register a PowerShell script block as a scalar user-defined function.

```powershell
# Simple scalar function
$conn.CreateFunction('double_value', { param([int]$x) $x * 2 }, @([int]), [int])
$result = $conn.sql("SELECT double_value(21)")  # Returns 42

# String manipulation function
$conn.CreateFunction('format_name', {
    param([string]$first, [string]$last)
    "$last, $first"
}, @([string], [string]), [string])

$result = $conn.sql("SELECT format_name('John', 'Doe')")
```

#### .CreateTableFunction(name, scriptBlock, parameterTypes, columnDefinitions)

Register a PowerShell script block as a table-valued user-defined function.

```powershell
# Table function returning multiple rows
$conn.CreateTableFunction('get_fruits', {
    param([string]$color)
    @(
        @{ name = 'Apple'; color = 'Red'; price = 1.50 },
        @{ name = 'Banana'; color = 'Yellow'; price = 0.75 },
        @{ name = 'Orange'; color = 'Orange'; price = 1.25 }
    ) | Where-Object { $_.color -eq $color }
}, @([string]), @('name VARCHAR', 'color VARCHAR', 'price DOUBLE'))

$result = $conn.sql("SELECT * FROM get_fruits('Yellow')")
```

#### .CloseDB()

Properly close the database connection and free resources.

```powershell
$conn.CloseDB()
```

### Out-DuckData

Convert DuckDB data readers to PowerShell custom objects.

```powershell
# Manual reader usage
$cmd = $conn.CreateCommand()
$cmd.CommandText = "SELECT * FROM users"
$reader = $cmd.ExecuteReader()
$users = Out-DuckData -reader $reader
```

## 🔧 Advanced Usage

### Working with CSV Files

```powershell
# Read CSV directly
$data = $conn.sql("SELECT * FROM read_csv_auto('data.csv')")

# Write to CSV
$conn.sql("COPY (SELECT * FROM users) TO 'output.csv' WITH CSV")
```

### Parquet Files

```powershell
# Read Parquet
$data = $conn.sql("SELECT * FROM read_parquet('data.parquet')")

# Write to Parquet
$conn.sql("COPY (SELECT * FROM analytics) TO 'output.parquet' WITH PARQUET")
```

### JSON Data

```powershell
# Read JSON
$data = $conn.sql("SELECT * FROM read_json_auto('data.json')")
```

### Performance Tuning

```powershell
# High-performance configuration
$conn = New-DuckDBConnection -Threads 8 -MemoryLimit "4GB" -AdditionalOptions @{
    'enable_external_access' = 'false'
    'allow_unsigned_extensions' = 'true'
}
```

### MotherDuck Integration

```powershell
# Connect to MotherDuck
$conn = New-DuckDBConnection -Path "my_database" -MotherDuckToken $env:MOTHERDUCK_TOKEN

# Query remote data
$data = $conn.sql("SELECT * FROM my_table")
```

## Requirements

- **PowerShell / .NET for DuckDB.NET 2.x**: PowerShell 7.4+ running on .NET 8 or later
- **DuckDB**: Bundled native library and matching DuckDB.NET managed assemblies
- **Dependencies**: Apache.Arrow and Apache.Arrow.Scalars are installed by the upgrade script

### Upgrading DuckDB assemblies

Close PowerShell sessions using PaperinikDB before upgrading: loaded DLLs cannot
be replaced reliably, and `Import-Module -Force` does not unload .NET assemblies.
In a fresh session, run:

```powershell
.\Upgrade-DuckDBAssemblies.ps1 -Framework net10 # Use net8 on .NET 8
.\Update-HelpVersions.ps1
```

Restart PowerShell again before importing and testing:

```powershell
Import-Module .\PaperinikDB.psd1
$conn = New-DuckDBConnection
$conn.sql('FROM pragma_version();')
$conn.CloseDB()
.\tests\test_upgrade.ps1
```

The upgrade script reads package manifests to install managed dependencies,
including transitive dependencies. `Update-HelpVersions.ps1` only updates help
metadata from `PaperinikDB.psd1`; it does not install libraries or change the
module version. DuckDB.NET 2.x also introduces API/type changes; see its
[upgrade guide](https://duckdb.net/docs/upgrade-to-2.0.html).

## Testing

Run the comprehensive test suite:

```powershell
# Import module and run tests
Import-Module PaperinikDB -Force
.\tests\test_comprehensive.ps1
```

## Contributing

We welcome contributions! Please see our [Contributing Guide](CONTRIBUTING.md) for details.

1. Fork the repository
2. Create a feature branch
3. Make your changes
4. Add tests if applicable
5. Submit a pull request

## License

This project is licensed under the MIT License - see the [LICENSE](LICENSE) file for details.

## Acknowledgments

- [DuckDB](https://duckdb.org/) - The fast analytical database
- [DuckDB.NET](https://github.com/Giorgi/DuckDB.NET) - .NET bindings for DuckDB
- [Doug Finke](https://github.com/dfinke) - Inspiration from PSDuckDB project
- [PSDuckDB](https://github.com/dfinke/PSDuckDB) - Original PowerShell DuckDB integration
- PowerShell Community for inspiration and best practices

## Support

- **Issues**: [GitHub Issues](https://github.com/OpusTecnica/PaperinikDB/issues)
- **Discussions**: [GitHub Discussions](https://github.com/OpusTecnica/PaperinikDB/discussions)
- **Email**: posh@opustecnica.com

---

**PaperinikDB** - Bringing the power of DuckDB to PowerShell!
