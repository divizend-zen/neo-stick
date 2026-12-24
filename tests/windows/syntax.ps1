# prepare.ps1 must run in the PowerShell 5.1 that Windows brings along.
$ErrorActionPreference = 'Stop'
Install-Module PSScriptAnalyzer -RequiredVersion 1.22.0 -Force -Scope CurrentUser
Import-Module PSScriptAnalyzer
$rules = @{ IncludeRules = @('PSUseCompatibleSyntax'); Rules = @{ PSUseCompatibleSyntax = @{ Enable = $true; TargetVersions = @('5.1') } } }
# The check has to find something in a line that 5.1 can't read, or it isn't working.
if (-not (Invoke-ScriptAnalyzer -ScriptDefinition '$a = $b ?? 1' -Settings $rules)) { 'the check itself does not work'; exit 1 }
$found = Invoke-ScriptAnalyzer "$PSScriptRoot/../../windows/prepare.ps1" -Settings $rules
if ($found) { $found | Format-Table -AutoSize | Out-String; exit 1 }
'only PowerShell 5.1 syntax'
