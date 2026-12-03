@{
    RootModule = 'S8.M365.psm1'
    ModuleVersion = '1.1.1'
    GUID = 'adf8fb8d-6980-4174-a212-a85c9eb88318'
    Author = 'System 8'
    Description = 'Read-only Microsoft 365 connections, evidence collection and report helpers for System 8.'
    PowerShellVersion = '5.1'
    FunctionsToExport = @(
        'Complete-S8Run', 'Connect-S8Graph', 'Export-S8Data', 'Get-S8Configuration',
        'Get-S8Fixture', 'Get-S8GraphCollection', 'Initialize-S8Runtime',
        'Invoke-S8Collection', 'Invoke-S8SourceCollection', 'Set-S8Configuration', 'Write-S8Report'
    )
    CmdletsToExport = @()
    VariablesToExport = @()
    AliasesToExport = @()
}
