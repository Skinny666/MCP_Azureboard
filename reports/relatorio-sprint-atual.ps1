[CmdletBinding()]
param(
    [string]$IterationName,
    [string]$OutputPath
)

Set-StrictMode -Version Latest

$repoRoot = Split-Path -Parent $PSScriptRoot
$localConfigPath = Join-Path $repoRoot "config\local.ps1"
$modulePath = Join-Path $repoRoot "src\AzureBoard\AzureBoard.psd1"

if (Test-Path $localConfigPath) {
    . $localConfigPath
}

Import-Module $modulePath -Force

function Get-IterationWindowText {
    param(
        [object]$Iteration
    )

    $attributes = $Iteration.attributes
    if ($null -eq $attributes) {
        return "Sem janela informada"
    }

    $start = if ($attributes.startDate) { ([datetime]$attributes.startDate).ToString("dd/MM/yyyy") } else { "?" }
    $finish = if ($attributes.finishDate) { ([datetime]$attributes.finishDate).ToString("dd/MM/yyyy") } else { "?" }
    return "$start -> $finish"
}

function Get-AssignedDisplayName {
    param(
        [object]$Item
    )

    $assignedTo = Get-ADOFieldValue -Source $Item -FieldName "System.AssignedTo"
    if ($assignedTo -and $assignedTo.displayName) {
        return [string]$assignedTo.displayName
    }

    return "Unassigned"
}

function Get-ItemEffort {
    param(
        [object]$Item
    )

    return [double](Get-ADOFieldValue -Source $Item -FieldName "Microsoft.VSTS.Scheduling.Effort" -Default 0)
}

function Add-ReportLine {
    param(
        [System.Collections.Generic.List[string]]$Buffer,
        [string]$Text = ""
    )

    $Buffer.Add($Text)
}

$cfg = Get-ADOConfig

$targetIteration = if ($IterationName) {
    @(Get-ADOSprints | Where-Object { $_.name -eq $IterationName -or $_.path -eq $IterationName }) | Select-Object -First 1
} else {
    @(Get-ADOCurrentSprint) | Select-Object -First 1
}

if ($null -eq $targetIteration) {
    throw "Nao foi possivel resolver a sprint. Informe -IterationName manualmente."
}

$iterationPath = if ($targetIteration.path) { $targetIteration.path } else { "$($cfg.Project)\$($targetIteration.name)" }
$iterationLabel = if ($targetIteration.name) { $targetIteration.name } else { $iterationPath }

$fields = @(
    "System.Id",
    "System.Title",
    "System.State",
    "System.WorkItemType",
    "System.AssignedTo",
    "System.IterationPath",
    "Microsoft.VSTS.Scheduling.Effort",
    "Microsoft.VSTS.Common.StateChangeDate"
)

$wiql = @"
SELECT [System.Id]
FROM WorkItems
WHERE [System.TeamProject] = '$($cfg.Project)'
  AND [System.State] <> 'Removed'
  AND [System.IterationPath] = '$iterationPath'
ORDER BY [System.ChangedDate] DESC
"@

$items = @(Get-ADOWorkItemsByWiql -Wiql $wiql -Fields $fields)
$totalEffort = ($items | ForEach-Object { Get-ItemEffort -Item $_ } | Measure-Object -Sum).Sum
$doneItems = @($items | Where-Object { (Get-ADOFieldValue -Source $_ -FieldName "System.State" -Default "") -eq "Done" })
$stateSummary = @(
    $items |
    Group-Object { Get-ADOFieldValue -Source $_ -FieldName "System.State" -Default "Unknown" } |
    Sort-Object Count -Descending
)
$assigneeSummary = @(
    $items |
    Group-Object { Get-AssignedDisplayName -Item $_ } |
    Sort-Object Count -Descending |
    Select-Object -First 5
)

$lines = [System.Collections.Generic.List[string]]::new()
$generatedAt = Get-Date -Format "dd/MM/yyyy HH:mm"
$progress = if ($items.Count -gt 0) { [math]::Round(($doneItems.Count / $items.Count) * 100, 1) } else { 0 }

Add-ReportLine -Buffer $lines -Text ("=" * 72)
Add-ReportLine -Buffer $lines -Text "RELATORIO DE SPRINT"
Add-ReportLine -Buffer $lines -Text ("Projeto       : {0}" -f $cfg.Project)
Add-ReportLine -Buffer $lines -Text ("Sprint        : {0}" -f $iterationLabel)
Add-ReportLine -Buffer $lines -Text ("Janela        : {0}" -f (Get-IterationWindowText -Iteration $targetIteration))
Add-ReportLine -Buffer $lines -Text ("Gerado em     : {0}" -f $generatedAt)
Add-ReportLine -Buffer $lines -Text ("=" * 72)
Add-ReportLine -Buffer $lines
Add-ReportLine -Buffer $lines -Text ("Total de cards: {0}" -f $items.Count)
Add-ReportLine -Buffer $lines -Text ("Effort total  : {0:0.##}h" -f $totalEffort)
Add-ReportLine -Buffer $lines -Text ("Concluidos    : {0} ({1}%)" -f $doneItems.Count, $progress)
Add-ReportLine -Buffer $lines
Add-ReportLine -Buffer $lines -Text "Estados:"
foreach ($state in $stateSummary) {
    Add-ReportLine -Buffer $lines -Text ("  - {0}: {1}" -f $state.Name, $state.Count)
}

Add-ReportLine -Buffer $lines
Add-ReportLine -Buffer $lines -Text "Top responsaveis:"
foreach ($assignee in $assigneeSummary) {
    Add-ReportLine -Buffer $lines -Text ("  - {0}: {1}" -f $assignee.Name, $assignee.Count)
}

Add-ReportLine -Buffer $lines
Add-ReportLine -Buffer $lines -Text "Cards recentes:"
foreach ($item in ($items | Select-Object -First 10)) {
    $id = Get-ADOFieldValue -Source $item -FieldName "System.Id" -Default $item.id
    $title = Get-ADOFieldValue -Source $item -FieldName "System.Title" -Default "(sem titulo)"
    $state = Get-ADOFieldValue -Source $item -FieldName "System.State" -Default "Unknown"
    $effort = Get-ItemEffort -Item $item
    Add-ReportLine -Buffer $lines -Text ("  - #{0} [{1}] {2} ({3:0.##}h)" -f $id, $state, $title, $effort)
}

$reportText = $lines -join [Environment]::NewLine

if ($OutputPath) {
    $resolvedOutputPath = $OutputPath
    $outputDirectory = Split-Path -Parent $resolvedOutputPath
    if ($outputDirectory) {
        New-Item -ItemType Directory -Path $outputDirectory -Force | Out-Null
    }

    Set-Content -Path $resolvedOutputPath -Value $reportText -Encoding UTF8
}

$reportText
