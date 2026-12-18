$m = [Environment]::GetEnvironmentVariable('Path','Machine') -split ';'
$u = [Environment]::GetEnvironmentVariable('Path','User') -split ';'
Write-Output ("MATCHES: " + (($m+$u) -match 'flutter|android|jdk|gradle|java'))
Write-Output ("ANDROID_HOME(machine): " + [Environment]::GetEnvironmentVariable('ANDROID_HOME','Machine'))
Write-Output ("ANDROID_HOME(user): " + [Environment]::GetEnvironmentVariable('ANDROID_HOME','User'))
Write-Output ("FLUTTER_ROOT: " + [Environment]::GetEnvironmentVariable('FLUTTER_ROOT','User'))
