[Console]::InputEncoding  = [System.Text.Encoding]::UTF8
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

# 0. Sikre skrivbar arbeidsmappe (unngå C:\Windows\System32)
$arbeidsMappe = $PWD.Path
if ($arbeidsMappe -like "$env:WINDIR*") {
    $arbeidsMappe = "$env:USERPROFILE\Desktop"
    Set-Location $arbeidsMappe
    Write-Host "Byttet arbeidsmappe til $arbeidsMappe for skrivetilgang." -ForegroundColor DarkGray
}

# 1. Installer llama.cpp kun hvis llama-tts mangler
if (-not (Get-Command llama-tts -ErrorAction SilentlyContinue)) {
    Write-Host "Installerer llama.cpp..." -ForegroundColor Yellow
    winget install llama.cpp --accept-package-agreements --accept-source-agreements
    $env:Path = [System.Environment]::GetEnvironmentVariable("Path", "Machine") + ";" +
                [System.Environment]::GetEnvironmentVariable("Path", "User")
    if (-not (Get-Command llama-tts -ErrorAction SilentlyContinue)) {
        Write-Host "Start terminalen på nytt etter installasjon av llama.cpp." -ForegroundColor Red
        return
    }
}

# 2. Finn eksisterende Chatterbox GGUF-filer lokalt (støtter Windows-symlenker)
$hfHub = if ($env:HF_HOME) { "$env:HF_HOME\hub" } else { "$env:USERPROFILE\.cache\huggingface\hub" }
$søkeMapper = @(
    "$hfHub\models--ggml-org--chatterbox-GGUF\snapshots",
    "$env:LOCALAPPDATA\llama.cpp",
    $arbeidsMappe
) | Where-Object { Test-Path $_ }

function Finn-ChatterboxFiler {
    param([string[]]$Mapper)
    $alleGguf = foreach ($m in $Mapper) {
        Get-ChildItem -Path $m -Recurse -Filter "*.gguf" -ErrorAction SilentlyContinue |
            Where-Object { $_.LinkType -or $_.Length -gt 10MB }
    }
    $mmproj = $alleGguf | Where-Object { $_.Name -like "mmproj*chatterbox*.gguf" } | Select-Object -First 1
    $modell = $alleGguf | Where-Object { $_.Name -like "*chatterbox*.gguf" -and $_.Name -notlike "mmproj*" } | Select-Object -First 1
    return @{ Modell = $modell; Mmproj = $mmproj }
}

$ufullstendig = Get-ChildItem "$hfHub\models--ggml-org--chatterbox-GGUF\blobs" -Filter "*.incomplete" -ErrorAction SilentlyContinue
$funnet = Finn-ChatterboxFiler -Mapper $søkeMapper

# 3. Last ned kun én gang dersom filene mangler eller er ufullstendige
if (-not $funnet.Modell -or -not $funnet.Mmproj -or $ufullstendig) {
    Write-Host "Laster ned Chatterbox fra Hugging Face (kun første gang)..." -ForegroundColor Yellow
    llama-tts -hf ggml-org/chatterbox-GGUF -c 2048 -ngl 99 -p "Klar." --tts-lang no --output "$env:TEMP\tts_init.wav"
    if (-not (Test-Path "$env:TEMP\tts_init.wav") -or (Get-Item "$env:TEMP\tts_init.wav").Length -le 44) {
        Write-Host "Nedlasting feilet. Sjekk internettforbindelse eller diskplass." -ForegroundColor Red
        return
    }
    Remove-Item "$env:TEMP\tts_init.wav" -ErrorAction SilentlyContinue

    $søkeMapper = @("$hfHub\models--ggml-org--chatterbox-GGUF\snapshots", "$env:LOCALAPPDATA\llama.cpp") | Where-Object { Test-Path $_ }
    $funnet = Finn-ChatterboxFiler -Mapper $søkeMapper
}

$modellSti = $funnet.Modell.FullName
$mmprojSti = $funnet.Mmproj.FullName

# 4. Hjelpefunksjoner for bedre norsk uttale og flyt
function Konverter-TallTilNorsk {
    param([long]$n)
    if ($n -lt 0) { return "minus " + (Konverter-TallTilNorsk (-$n)) }
    if ($n -eq 0) { return "null" }
    if ($n -ge 1000000) { return "$n" }

    $enere = @("", "en", "to", "tre", "fire", "fem", "seks", "sju", "åtte", "ni",
               "ti", "elleve", "tolv", "tretten", "fjorten", "femten", "seksten", "sytten", "atten", "nitten")
    $tiere = @("", "", "tjue", "tretti", "førti", "femti", "seksti", "sytti", "åtti", "nitti")

    $deler = @()
    if ($n -ge 1000) {
        $tusen = [math]::Floor($n / 1000)
        $n = $n % 1000
        if ($tusen -eq 1) { $deler += "ett tusen" }
        else { $deler += "$(Konverter-TallTilNorsk $tusen) tusen" }
    }
    if ($n -ge 100) {
        $hundre = [math]::Floor($n / 100)
        $n = $n % 100
        if ($hundre -eq 1) { $deler += "ett hundre" }
        else { $deler += "$($enere[$hundre]) hundre" }
    }
    if ($n -gt 0) {
        if ($deler.Count -gt 0) { $deler += "og" }
        if ($n -lt 20) {
            $deler += $enere[$n]
        } else {
            $t = [math]::Floor($n / 10)
            $e = $n % 10
            $deler += "$($tiere[$t])$($enere[$e])"
        }
    }
    return ($deler -join " ")
}

function Normaliser-NorskTekst {
    param([string]$t)
    $t = $t -replace '[\r\n]+', ' '
    $t = $t -replace '\bf\.eks\.', 'for eksempel'
    $t = $t -replace '\bbl\.a\.', 'blant annet'
    $t = $t -replace '\bosv\.', 'og så videre'
    $t = $t -replace '\bca\.', 'cirka'
    $t = $t -replace '\bdvs\.', 'det vil si'
    $t = $t -replace '\bpga\.', 'på grunn av'
    $t = $t -replace '\bkl\.', 'klokka'
    $t = $t -replace '\bnr\.', 'nummer'
    $t = $t -replace '\bkr\.?\s*(\d+)', '$1 kroner'
    $t = $t -replace '(\d+)\s*%', '$1 prosent'
    $t = $t -replace '\s*&\s*', ' og '
    $t = [regex]::Replace($t, '\b\d{1,6}\b', {
        param($m)
        Konverter-TallTilNorsk ([long]$m.Value)
    })
    return ($t -replace '\s{2,}', ' ').Trim()
}

function Del-OppSetninger {
    param([string]$t, [int]$maksLengde = 220)
    $setninger = [regex]::Split($t, '(?<=[.!?])\s+') | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }
    $bolker = @()
    $gjeldende = ""
    foreach ($s in $setninger) {
        if ($gjeldende.Length -eq 0) {
            $gjeldende = $s
        } elseif (($gjeldende.Length + 1 + $s.Length) -le $maksLengde) {
            $gjeldende += " " + $s
        } else {
            $bolker += $gjeldende
            $gjeldende = $s
        }
    }
    if ($gjeldende.Length -gt 0) { $bolker += $gjeldende }
    return $bolker
}

# 5. Automatisk valg av norsk referansestemme hvis stemme.wav / referanse.wav ligger i mappen
$speakerFil = $null
foreach ($kandidat in @("$arbeidsMappe\stemme.wav", "$arbeidsMappe\referanse.wav")) {
    if (Test-Path $kandidat) {
        $speakerFil = (Resolve-Path $kandidat).Path
        break
    }
}

$fil = "$arbeidsMappe\norsk.wav"
$outLog = "$env:TEMP\llama_tts_out.log"
$errLog = "$env:TEMP\llama_tts_err.log"
$frames = @(
    "$([char]0x23F3) |",
    "$([char]0x23F3) /",
    "$([char]0x231B) -",
    "$([char]0x231B) \"
)

Write-Host "Klar! Kommandoer: 'exit' (avslutt), '/gjenta' (spill av sist), '/stemme fil.wav' (klon stemme), '/lagre navn.wav'" -ForegroundColor Cyan
if ($speakerFil) {
    Write-Host "Aktiv referansestemme: $speakerFil" -ForegroundColor DarkGray
}

# 6. Interaktiv tekst-prompt (offline mot lokale GGUF-filer)
while ($true) {
    $tekst = Read-Host "`nTekst"
    if ($null -eq $tekst) { break }

    $trimmet = $tekst.Trim()
    if ($trimmet -match '^(/?(exit|quit|avslutt)|q)$') { break }
    if ([string]::IsNullOrWhiteSpace($trimmet)) { continue }

    # Innebygde hurtigkommandoer
    if ($trimmet -eq "/gjenta") {
        if ((Test-Path $fil) -and (Get-Item $fil).Length -gt 44) {
            (New-Object Media.SoundPlayer $fil).PlaySync()
        } else {
            Write-Host "Ingen lydfil å spille av ennå." -ForegroundColor Yellow
        }
        continue
    }

    if ($trimmet -like "/stemme*") {
        $arg = ($trimmet -replace '^/stemme\s*', '').Trim('"').Trim()
        if ($arg -eq "av" -or [string]::IsNullOrWhiteSpace($arg)) {
            $speakerFil = $null
            Write-Host "Tilbakestilt til standardstemme." -ForegroundColor Green
        } elseif (Test-Path $arg) {
            $speakerFil = (Resolve-Path $arg).Path
            Write-Host "Bruker referansestemme: $speakerFil" -ForegroundColor Green
        } else {
            Write-Host "Fant ikke lydfilen: $arg" -ForegroundColor Red
        }
        continue
    }

    if ($trimmet -like "/lagre*") {
        $mål = ($trimmet -replace '^/lagre\s*', '').Trim('"').Trim()
        if ([string]::IsNullOrWhiteSpace($mål)) {
            $mål = "$arbeidsMappe\norsk_$(Get-Date -Format 'yyyyMMdd_HHmmss').wav"
        }
        if (Test-Path $fil) {
            Copy-Item $fil $mål -Force
            Write-Host "Lagret kopi som $mål" -ForegroundColor Green
        }
        continue
    }

    $renTekst = Normaliser-NorskTekst $trimmet
    $bolker = Del-OppSetninger $renTekst
    $avbrutt = $false

    foreach ($bolk in $bolker) {
        Remove-Item $fil -ErrorAction SilentlyContinue
        $safeTekst = $bolk -replace '"', '\"'
        $speakerArg = if ($speakerFil) { "--tts-speaker-file `"$speakerFil`"" } else { "" }
        $argList = "-m `"$modellSti`" --mmproj `"$mmprojSti`" -c 2048 -ngl 99 $speakerArg -p `"$safeTekst`" --tts-lang no --output `"$fil`""

        $proc = Start-Process -FilePath "llama-tts" -ArgumentList $argList -NoNewWindow `
            -RedirectStandardOutput $outLog -RedirectStandardError $errLog -PassThru
        $null = $proc.Handle

        $i = 0
        while (-not $proc.HasExited) {
            if ([Console]::KeyAvailable) {
                $tast = [Console]::ReadKey($true)
                if ($tast.Key -eq [ConsoleKey]::Escape) {
                    $proc.Kill()
                    $avbrutt = $true
                    break
                }
            }
            Write-Host -NoNewline ("`r" + $frames[$i % $frames.Length] + " Genererer tale...")
            Start-Sleep -Milliseconds 150
            $i++
        }
        $proc.WaitForExit()
        Write-Host -NoNewline "`r                         `r"

        if ($avbrutt) {
            Write-Host "Avbrutt." -ForegroundColor Yellow
            break
        }

        if ((Test-Path $fil) -and (Get-Item $fil).Length -gt 44) {
            (New-Object Media.SoundPlayer $fil).PlaySync()
        } else {
            Write-Host "Feil under generering:" -ForegroundColor Red
            Get-Content $errLog -Tail 5
            break
        }
    }
}

Write-Host "Avsluttet." -ForegroundColor DarkGray
return
