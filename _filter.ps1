Get-Content _cjk_list.txt -Encoding UTF8 | ForEach-Object {
  $i = $_.IndexOf('||')
  $head = if ($i -ge 0) { $_.Substring(0, $i) } else { '' }
  $line = if ($i -ge 0) { $_.Substring($i+2) } else { $_ }
  $trimmed = $line.TrimStart()
  if ($line -notmatch '\s' -or $true) {}
  if ($trimmed.StartsWith('///') -or $trimmed.StartsWith('//') -or $trimmed.StartsWith('*') -or $trimmed.StartsWith('/')) { return }
  if ($line.Contains(' /*')) { return }
  Write-Output ($head + '||' + $line.Trim())
}
