[CmdletBinding()]
param(
    [Parameter(ValueFromRemainingArguments = $true)]
    [string[]]$Command
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$repoRoot         = Split-Path -Parent $PSScriptRoot
$localConfigPath  = Join-Path $repoRoot "config\local.ps1"
$modulePath       = Join-Path $repoRoot "src\AzureBoard\AzureBoard.psd1"
$sprintReportPath = Join-Path $repoRoot "reports\relatorio-sprint-atual.ps1"

if (Test-Path $localConfigPath) { . $localConfigPath }
Import-Module $modulePath -Force

$script:WiFields = @(
    "System.Id", "System.Title", "System.WorkItemType", "System.State",
    "System.AssignedTo", "System.IterationPath", "Microsoft.VSTS.Scheduling.Effort"
)

function Write-Success {
    param([object]$Data)
    [ordered]@{ ok = $true; data = $Data } | ConvertTo-Json -Depth 10
}

function Write-Failure {
    param([string]$Message, [string]$Code = "ERROR")
    [ordered]@{ ok = $false; error = $Message; code = $Code } | ConvertTo-Json -Depth 5
    exit 1
}

function Get-CommandTail {
    param([string[]]$Source)
    if ($null -eq $Source -or $Source.Count -le 1) { return @() }
    return @($Source[1..($Source.Count - 1)])
}

function Format-WorkItemSummary {
    param([object]$Item)
    $a = Get-ADOFieldValue -Source $Item -FieldName "System.AssignedTo"
    [ordered]@{
        id         = Get-ADOFieldValue -Source $Item -FieldName "System.Id" -Default $Item.id
        title      = Get-ADOFieldValue -Source $Item -FieldName "System.Title"
        type       = Get-ADOFieldValue -Source $Item -FieldName "System.WorkItemType"
        state      = Get-ADOFieldValue -Source $Item -FieldName "System.State"
        assignedTo = if ($a) { $a.displayName } else { $null }
        effort     = Get-ADOFieldValue -Source $Item -FieldName "Microsoft.VSTS.Scheduling.Effort"
        iteration  = Get-ADOFieldValue -Source $Item -FieldName "System.IterationPath"
    }
}

function Resolve-CliArgs {
    param([string[]]$Argv)
    $result = [ordered]@{ _pos = [System.Collections.Generic.List[string]]::new() }
    $i = 0
    while ($i -lt $Argv.Count) {
        $token = $Argv[$i]
        if ($token -match '^-') {
            $key = $token.TrimStart('-').ToLowerInvariant()
            if (($i + 1) -lt $Argv.Count -and $Argv[$i + 1] -notmatch '^-') {
                $result[$key] = $Argv[$i + 1]
                $i += 2
            } else {
                $result[$key] = $true
                $i++
            }
        } else {
            $result['_pos'].Add($token)
            $i++
        }
    }
    return $result
}

$script:DevCache = $null

function Resolve-Dev {
    param([string]$Alias)
    if ([string]::IsNullOrWhiteSpace($Alias)) { return $null }

    if ($Alias -match '@') {
        return [ordered]@{ email = $Alias; displayName = $Alias }
    }

    if ($null -eq $script:DevCache) {
        $cfg    = Get-ADOConfig
        $teams  = (Invoke-ADO -Path "/_apis/projects/$([uri]::EscapeDataString($cfg.Project))/teams" -Method GET).value
        $teamId = $teams[0].id
        $script:DevCache = (Invoke-ADO -Path "/_apis/projects/$([uri]::EscapeDataString($cfg.Project))/teams/$teamId/members" -Method GET).value
    }

    $byName = @($script:DevCache | Where-Object { $_.identity.displayName -ieq $Alias })
    if ($byName.Count -eq 1) {
        $id = $byName[0].identity
        return [ordered]@{ email = $id.uniqueName; displayName = $id.displayName }
    }

    $escaped = [regex]::Escape($Alias)
    $byEmail = @($script:DevCache | Where-Object { $_.identity.uniqueName -imatch "^${escaped}@" })
    if ($byEmail.Count -eq 1) {
        $id = $byEmail[0].identity
        return [ordered]@{ email = $id.uniqueName; displayName = $id.displayName }
    }

    $candidates = @(@($byName) + @($byEmail) | Sort-Object { $_.identity.displayName } -Unique)
    if ($candidates.Count -gt 1) {
        $list = ($candidates | ForEach-Object { "$($_.identity.displayName) <$($_.identity.uniqueName)>" }) -join '; '
        Write-Failure "Dev '$Alias' ambiguo. Candidatos: $list" "DEV_AMBIGUOUS"
    }

    Write-Failure "Dev '$Alias' nao encontrado. Use displayName exato ou email." "DEV_NOT_FOUND"
}

function Resolve-Sprint {
    param([string]$SprintArg)
    if ([string]::IsNullOrWhiteSpace($SprintArg)) { return $null }

    $cfg     = Get-ADOConfig
    $sprints = @(Get-ADOSprints)

    $match = @($sprints | Where-Object { $_.name -ieq $SprintArg })
    if ($match.Count -gt 0) { return "$($cfg.Project)\$($match[0].name)" }

    $match = @($sprints | Where-Object { $_.name -imatch "sprint\s+0*$([regex]::Escape($SprintArg))\b" })
    if ($match.Count -gt 0) { return "$($cfg.Project)\$($match[0].name)" }

    $available = ($sprints | Select-Object -ExpandProperty name) -join ', '
    Write-Failure "Sprint '$SprintArg' nao encontrada. Disponiveis: $available" "SPRINT_NOT_FOUND"
}

function Invoke-CardCreate {
    param([string[]]$Argv)

    $p   = Resolve-CliArgs $Argv
    $pos = $p['_pos']

    if ($pos.Count -eq 0) {
        Write-Failure "Uso: card create <titulo> [-effort n] [-dev alias] [-sprint n] [-state estado]" "USAGE"
    }

    $title = $pos[0]

    $extraFields = @{}
    if ($p.Contains('effort')) { $extraFields['Microsoft.VSTS.Scheduling.Effort'] = [double]$p['effort'] }
    if ($p.Contains('sprint')) { $extraFields['System.IterationPath'] = Resolve-Sprint $p['sprint'] }
    if ($p.Contains('state'))  { $extraFields['System.State'] = $p['state'] }
    if ($p.Contains('dev')) {
        $devInfo = Resolve-Dev $p['dev']
        $extraFields['System.AssignedTo'] = $devInfo.email
    }

    $created = New-ADOWorkItem -Title $title -Fields $extraFields -BypassRules
    $item    = Get-ADOWorkItem -Id $created.id -Fields $script:WiFields

    Write-Success (Format-WorkItemSummary $item)
}

function Invoke-CardMove {
    param([string[]]$Argv)

    $p   = Resolve-CliArgs $Argv
    $pos = $p['_pos']

    if ($pos.Count -lt 2) {
        Write-Failure "Uso: card move <id> <estado> [-dev alias]" "USAGE"
    }

    $id = 0
    if (-not [int]::TryParse($pos[0], [ref]$id)) {
        Write-Failure "ID invalido: '$($pos[0])'. Deve ser numerico." "INVALID_ID"
    }
    $state = $pos[1]

    $fields = @{ 'System.State' = $state }
    if ($p.Contains('dev')) {
        $devInfo = Resolve-Dev $p['dev']
        $fields['System.AssignedTo'] = $devInfo.email
    }

    Update-ADOWorkItem -Id $id -Fields $fields -BypassRules | Out-Null
    $item = Get-ADOWorkItem -Id $id -Fields $script:WiFields

    Write-Success (Format-WorkItemSummary $item)
}

function Invoke-CardComment {
    param([string[]]$Argv)

    $p   = Resolve-CliArgs $Argv
    $pos = $p['_pos']

    if ($pos.Count -lt 2) {
        Write-Failure "Uso: card comment <id> <texto> [-dev alias]" "USAGE"
    }

    $id = 0
    if (-not [int]::TryParse($pos[0], [ref]$id)) {
        Write-Failure "ID invalido: '$($pos[0])'. Deve ser numerico." "INVALID_ID"
    }
    $text = $pos[1]

    if ($p.Contains('dev')) {
        $devInfo = Resolve-Dev $p['dev']
        $text    = "$text ($($devInfo.displayName))"
    }

    $comment = Add-ADOWorkItemComment -Id $id -Text $text

    Write-Success ([ordered]@{
        workItemId = $id
        commentId  = $comment.id
        text       = $comment.text
        createdBy  = $comment.createdBy.displayName
        createdAt  = $comment.createdDate
    })
}

function Invoke-CardCommand {
    param([string[]]$Arguments)

    if ($Arguments.Count -eq 0) {
        Write-Failure "Subcomando obrigatorio. Use: card create | card move | card comment" "USAGE"
    }

    $sub  = $Arguments[0].ToLowerInvariant()
    $tail = Get-CommandTail $Arguments

    switch ($sub) {
        'create'  { Invoke-CardCreate  $tail }
        'move'    { Invoke-CardMove    $tail }
        'comment' { Invoke-CardComment $tail }
        default   { Write-Failure "Subcomando card invalido: '$sub'. Use create | move | comment" "USAGE" }
    }
}

function Invoke-WorkItemCommand {
    param([string[]]$Arguments)

    if ($Arguments.Count -lt 2 -or $Arguments[0].ToLowerInvariant() -ne 'get') {
        Write-Failure "Subcomando invalido. Use: workitem get <id>" "USAGE"
    }

    $id = 0
    if (-not [int]::TryParse($Arguments[1], [ref]$id)) {
        Write-Failure "ID invalido: '$($Arguments[1])'." "INVALID_ID"
    }

    $item = Get-ADOWorkItem -Id $id -Fields $script:WiFields
    Write-Success (Format-WorkItemSummary $item)
}

function Invoke-ConfigCommand {
    param([string[]]$Arguments)

    if ($Arguments.Count -eq 0 -or $Arguments[0].ToLowerInvariant() -ne 'test') {
        Write-Failure "Subcomando invalido. Use: config test" "USAGE"
    }

    $cfg = Get-ADOConfig

    $connected     = $false
    $pingMs        = $null
    $projectsFound = $null
    $pingError     = $null

    try {
        $t0            = [datetime]::UtcNow
        $resp          = Invoke-ADO -Path '/_apis/projects?$top=1' -Method GET
        $pingMs        = [math]::Round(([datetime]::UtcNow - $t0).TotalMilliseconds)
        $connected     = $true
        $projectsFound = $resp.count
    } catch {
        $pingError = $_.Exception.Message
    }

    $result = [ordered]@{
        org           = $cfg.Org
        project       = $cfg.Project
        apiVersion    = $cfg.ApiVersion
        patLoaded     = [bool]($env:ADO_PAT)
        connected     = $connected
        pingMs        = $pingMs
        projectsFound = $projectsFound
    }
    if ($pingError) { $result['pingError'] = $pingError }

    if (-not $connected) {
        [ordered]@{ ok = $false; error = $pingError; code = "CONNECTION_FAILED"; data = $result } | ConvertTo-Json -Depth 5
        exit 1
    }

    Write-Success $result
}

function Invoke-ReportSprintJson {
    $currentSprints = @(Get-ADOCurrentSprint)
    if ($currentSprints.Count -eq 0) {
        Write-Failure "Nenhuma sprint ativa encontrada no time." "NO_ACTIVE_SPRINT"
    }

    $sprint  = $currentSprints[0]
    $cfg     = Get-ADOConfig
    $iterPath = "$($cfg.Project)\$($sprint.name)"

    $wiql = "SELECT [System.Id] FROM WorkItems WHERE [System.TeamProject] = '$($cfg.Project)' AND [System.State] <> 'Removed' AND [System.IterationPath] = '$iterPath' ORDER BY [System.Id]"
    $items = @(Get-ADOWorkItemsByWiql -Wiql $wiql -Fields $script:WiFields)

    $doneItems  = @($items | Where-Object { (Get-ADOFieldValue -Source $_ -FieldName "System.State") -eq "Done" })
    $totalHours = ($items   | ForEach-Object { [double](Get-ADOFieldValue -Source $_ -FieldName "Microsoft.VSTS.Scheduling.Effort" -Default 0) } | Measure-Object -Sum).Sum
    $doneHours  = ($doneItems | ForEach-Object { [double](Get-ADOFieldValue -Source $_ -FieldName "Microsoft.VSTS.Scheduling.Effort" -Default 0) } | Measure-Object -Sum).Sum
    $pct        = if ($items.Count -gt 0) { [math]::Round($doneItems.Count / $items.Count * 100) } else { 0 }

    $byState = [ordered]@{}
    $items | Group-Object { Get-ADOFieldValue -Source $_ -FieldName "System.State" } |
        Sort-Object Name | ForEach-Object { $byState[$_.Name] = $_.Count }

    $cards = $items | ForEach-Object {
        $a = Get-ADOFieldValue -Source $_ -FieldName "System.AssignedTo"
        [ordered]@{
            id         = Get-ADOFieldValue -Source $_ -FieldName "System.Id" -Default $_.id
            title      = Get-ADOFieldValue -Source $_ -FieldName "System.Title"
            state      = Get-ADOFieldValue -Source $_ -FieldName "System.State"
            assignedTo = if ($a) { $a.displayName } else { $null }
            effort     = Get-ADOFieldValue -Source $_ -FieldName "Microsoft.VSTS.Scheduling.Effort"
        }
    }

    Write-Success ([ordered]@{
        sprint  = [ordered]@{
            name      = $sprint.name
            startDate = $sprint.attributes.startDate
            endDate   = $sprint.attributes.finishDate
            iteration = $iterPath
        }
        summary = [ordered]@{
            total          = $items.Count
            done           = $doneItems.Count
            progressPct    = $pct
            hoursEstimated = $totalHours
            hoursDone      = $doneHours
            byState        = $byState
        }
        cards   = @($cards)
    })
}

function Invoke-ReportCommand {
    param([string[]]$Arguments)

    if ($Arguments.Count -eq 0 -or $Arguments[0].ToLowerInvariant() -ne 'sprint-current') {
        Write-Failure "Subcomando invalido. Use: report sprint-current [-json]" "USAGE"
    }

    $extra = Get-CommandTail $Arguments
    $p     = Resolve-CliArgs $extra

    if ($p.Contains('json')) {
        Invoke-ReportSprintJson
    } else {
        & $sprintReportPath
    }
}

function Show-Help {
    @"
soluzi.ps1 â€” Azure DevOps CLI para Soluzi

Uso:
  .\cli\soluzi.ps1 <comando> [argumentos]

Comandos:
  help                                    Exibe esta ajuda
  config test                             Testa conexao real com a API do Azure DevOps
  workitem get <id>                       Retorna dados de um work item
  card create <titulo>                    Cria um card (Issue)
      [-effort <n>]                         Estimativa em horas
      [-dev <alias|email>]                  Responsavel (ex: luan, lucas)
      [-sprint <n|nome>]                    Sprint (ex: 5, "sprint 05 ...")
      [-state <estado>]                     Estado inicial (ex: Committed)
  card move <id> <estado>                 Move o card para outro estado
      [-dev <alias|email>]                  Atribui responsavel ao mover
  card comment <id> <texto>              Adiciona comentario ao card
      [-dev <alias|email>]                  Assina o dev no texto do comentario
  report sprint-current                   Relatorio textual da sprint ativa
  report sprint-current -json             Relatorio estruturado em JSON da sprint ativa

Saida (todos os comandos exceto report e help):
  Sucesso  ->  { "ok": true,  "data": { ... } }
  Erro     ->  { "ok": false, "error": "...", "code": "..." }

Exit codes:
  0  sucesso
  1  erro

Exemplos:
  .\cli\soluzi.ps1 card create "HDI - ajustes pos-deploy" -effort 6 -dev luan -sprint 5
  .\cli\soluzi.ps1 card move 145 "In Progress" -dev luan
  .\cli\soluzi.ps1 card comment 145 "0.5h ajuste de permissoes" -dev luan
  .\cli\soluzi.ps1 workitem get 145
  .\cli\soluzi.ps1 report sprint-current
"@.Trim()
}

try {
    if ($null -eq $Command -or $Command.Count -eq 0) {
        Show-Help
        exit 0
    }

    switch ($Command[0].ToLowerInvariant()) {
        'help'     { Show-Help }
        'config'   { Invoke-ConfigCommand  (Get-CommandTail $Command) }
        'workitem' { Invoke-WorkItemCommand (Get-CommandTail $Command) }
        'card'     { Invoke-CardCommand    (Get-CommandTail $Command) }
        'report'   { Invoke-ReportCommand  (Get-CommandTail $Command) }
        default    { Write-Failure "Comando desconhecido: '$($Command[0])'. Use help." "UNKNOWN_COMMAND" }
    }
} catch {
    [ordered]@{ ok = $false; error = $_.Exception.Message; code = "UNHANDLED_EXCEPTION" } | ConvertTo-Json -Depth 5
    exit 1
}
