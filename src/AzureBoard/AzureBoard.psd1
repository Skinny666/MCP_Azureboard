@{
    RootModule        = "AzureBoard.psm1"
    ModuleVersion     = "0.1.0"
    GUID              = "6ab24aef-cad0-4028-a709-0cd272463cdd"
    Author            = "skinn"
    CompanyName       = "Independent"
    Copyright         = "(c) skinn. All rights reserved."
    Description       = "PowerShell toolkit for Azure DevOps automation and reporting."
    PowerShellVersion = "5.1"
    FunctionsToExport = @(
        "Get-ADOConfig",
        "New-ADORequestUrl",
        "Invoke-ADO",
        "Search-ADOWorkItems",
        "Search-ADOWorkItemIds",
        "Get-ADOWorkItems",
        "Get-ADOWorkItemsByWiql",
        "Get-ADOFieldValue",
        "Get-ADOWorkItem",
        "New-ADOWorkItem",
        "Update-ADOWorkItem",
        "Add-ADOWorkItemComment",
        "Get-ADOProjects",
        "Get-ADORepos",
        "Get-ADOBranches",
        "Get-ADOPullRequests",
        "Get-ADOPipelines",
        "Get-ADOBuilds",
        "Start-ADOBuild",
        "Get-ADOTeams",
        "Get-ADOSprints",
        "Get-ADOCurrentSprint"
    )
    CmdletsToExport   = @()
    VariablesToExport = @()
    AliasesToExport   = @()
}
