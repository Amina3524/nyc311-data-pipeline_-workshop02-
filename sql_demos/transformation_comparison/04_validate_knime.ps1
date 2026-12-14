# Run from the repository root. Read-only; no database changes.
$ErrorActionPreference = 'Stop'
$files = @(
    '.\data\incoming\FULL_2024_01_10.csv',
    '.\data\incoming\INC_2024_11.csv',
    '.\data\incoming\INC_2024_12.csv'
)
$rows = @(foreach ($file in $files) { Import-Csv -LiteralPath $file -Encoding UTF8 })
$byId = @{}
foreach ($row in $rows) {
    $key = [string]$row.unique_key
    if ([string]::IsNullOrWhiteSpace($key)) { throw 'Missing unique_key. Check CSV headers.' }
    $byId[$key] = $row
}
$unique = @($byId.Values)
Write-Host "Total batch rows: $($rows.Count)"
Write-Host "Unique requests: $($byId.Count)"
Write-Host "Repeated keys across batches: $($rows.Count - $byId.Count)"
$unique | Group-Object { $_.created_date.Substring(0,7) } |
    Sort-Object Name | Select-Object Name, Count | Format-Table -AutoSize

$raw = @(Import-Csv -LiteralPath '.\data\raw\raw_311_2024_sample.csv' -Encoding UTF8)
$columns = $raw[0].PSObject.Properties.Name
$differences = 0
$missing = 0
foreach ($row in $raw) {
    $id = ([string]$row.unique_key).Trim()
    if (-not $byId.ContainsKey($id)) { $missing++; continue }
    $actual = $byId[$id]
    foreach ($column in $columns) {
        $expected = ([string]$row.$column).Trim()
        if ($column -eq 'agency') { $expected = $expected.ToUpperInvariant() }
        if ($expected -cne ([string]$actual.$column)) { $differences++ }
    }
}
Write-Host "Compared records: $($raw.Count)"
Write-Host "Missing records: $missing"
Write-Host "Field differences: $differences"
