# LayerExplode v1.1.2
# Runs on Windows PowerShell 5.1 / Windows 10-11; no external dependencies.
param(
    [string]$InputDir
)

$ErrorActionPreference = 'Stop'
$script:Version = 'v1.1.2'
$script:OutputName = 'Exploded_Layers.png'
$script:ManifestName = 'Layers.txt'
$script:CanvasWidth = 3840
$script:CanvasHeight = 3840

function Read-EnterOrSpace {
    param([string]$Prompt)
    Write-Host $Prompt -NoNewline
    while ($true) {
        try {
            $key = [Console]::ReadKey($true)
        }
        catch {
            # Fallback for non-interactive / redirected consoles.
            Write-Host ''
            $inputText = Read-Host '请输入后按回车（直接回车=默认；输入空格=编辑/选择）'
            if ($inputText -match '^\s+$') { return 'Space' }
            return 'Enter'
        }
        if ($key.Key -eq [ConsoleKey]::Enter) {
            Write-Host ' [回车]'
            return 'Enter'
        }
        if ($key.Key -eq [ConsoleKey]::Spacebar) {
            Write-Host ' [空格]'
            return 'Space'
        }
    }
}

function Get-StartupFolder {
    param([string]$Requested)
    if (-not [string]::IsNullOrWhiteSpace($Requested)) {
        # Keep the earlier feature: drag an external folder onto Main.bat.
        return Get-InputFolder -Requested $Requested
    }

    $defaultFolder = Join-Path $PSScriptRoot 'i'
    Write-Host ''
    Write-Host "默认素材目录：$defaultFolder" -ForegroundColor Cyan
    $choice = Read-EnterOrSpace -Prompt '回车：使用 i 文件夹    空格：手动选择其它文件夹  '
    if ($choice -eq 'Space') {
        return Get-InputFolder -Requested ''
    }

    if (-not [System.IO.Directory]::Exists($defaultFolder)) {
        [System.IO.Directory]::CreateDirectory($defaultFolder) | Out-Null
        Write-Host '已自动创建 i 文件夹。请把素材放进去。' -ForegroundColor Yellow
    }
    return (Get-Item -LiteralPath $defaultFolder).FullName
}

function Get-InputFolder {
    param([string]$Requested)
    if (-not [string]::IsNullOrWhiteSpace($Requested)) {
        $Requested = $Requested.Trim().Trim('"')
        if (-not (Test-Path -LiteralPath $Requested -PathType Container)) {
            throw "找不到素材文件夹：$Requested"
        }
        return (Get-Item -LiteralPath $Requested).FullName
    }

    Add-Type -AssemblyName System.Windows.Forms
    $dialog = [System.Windows.Forms.FolderBrowserDialog]::new()
    try {
        $dialog.Description = '选择包含图片和 Layers.txt 的素材文件夹'
        $dialog.ShowNewFolderButton = $false
        $result = $dialog.ShowDialog()
        if ($result -ne [System.Windows.Forms.DialogResult]::OK) { return $null }
        return $dialog.SelectedPath
    }
    finally {
        $dialog.Dispose()
    }
}

function Ensure-Manifest {
    param([string]$Folder)
    $manifest = Join-Path $Folder $script:ManifestName
    if (Test-Path -LiteralPath $manifest -PathType Leaf) { return $false }

    $files = @(Get-ChildItem -LiteralPath $Folder -File |
        Where-Object {
            ($_.Extension -match '^\.(png|jpg|jpeg)$') -and
            ($_.Name -ine $script:OutputName) -and
            ($_.Name -ine 'Exploded_Layers.__writing__.png')
        } | Sort-Object Name)
    if ($files.Count -eq 0) {
        throw '素材目录中没有 PNG/JPG 图片。请先把素材放进 i 文件夹，或在启动时按空格选择其它目录。'
    }

    $lines = New-Object 'System.Collections.Generic.List[string]'
    $lines.Add('# 从上到下排列 = 从最上面的工艺层到最下面的卡面。')
    $lines.Add('# 最后一行默认带 > 主图层标记。将 > 剪切到正面原图所在行即可。')
    $lines.Add('# 格式：> 图片文件名 | 左侧标签    或    图片文件名 | 左侧标签')
    for ($n = 0; $n -lt $files.Count; $n++) {
        $file = $files[$n]
        $label = [System.IO.Path]::GetFileNameWithoutExtension($file.Name)
        $prefix = if ($n -eq ($files.Count - 1)) { '> ' } else { '' }
        $lines.Add(('{0}{1} | {2}' -f $prefix, $file.Name, $label))
    }
    $utf8bom = [System.Text.UTF8Encoding]::new($true)
    [System.IO.File]::WriteAllLines($manifest, [string[]]$lines.ToArray(), $utf8bom)
    return $true
}

function Show-ManifestPreview {
    param([string]$ManifestPath)
    $utf8strict = [System.Text.UTF8Encoding]::new($false, $true)
    try {
        $allLines = [System.IO.File]::ReadAllLines($ManifestPath, $utf8strict)
    }
    catch {
        throw '读取 Layers.txt 失败。请使用 UTF-8 保存。'
    }
    Write-Host ''
    Write-Host '当前图层信息（从上到下）：' -ForegroundColor Cyan
    $index = 0
    foreach ($rawLine in $allLines) {
        $display = $rawLine.Trim()
        if ($display.Length -eq 0 -or $display.StartsWith('#')) { continue }
        $index++
        if ($display.StartsWith('>') -or $display.StartsWith('->') -or $display.StartsWith('→')) {
            Write-Host ("  {0,2}. {1}" -f $index, $display) -ForegroundColor Green
        }
        else {
            Write-Host ("  {0,2}. {1}" -f $index, $display)
        }
    }
    if ($index -eq 0) { Write-Host '  （尚无有效记录）' -ForegroundColor Yellow }
    Write-Host '  行首 > = 主图层；其上是工艺层，其下是完整卡面。' -ForegroundColor DarkGray
}

function Edit-Manifest {
    param([string]$ManifestPath)
    # Native modal editor rather than a Notepad process: Windows 11 Notepad may
    # reuse an existing tab, where Start-Process -Wait cannot reliably detect
    # that THIS document has closed. ShowDialog blocks until THIS editor closes.
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing

    $utf8strict = [System.Text.UTF8Encoding]::new($false, $true)
    $content = [System.IO.File]::ReadAllText($ManifestPath, $utf8strict)
    $form = [System.Windows.Forms.Form]::new()
    $editor = [System.Windows.Forms.TextBox]::new()
    $footer = [System.Windows.Forms.Panel]::new()
    $hint = [System.Windows.Forms.Label]::new()
    $done = [System.Windows.Forms.Button]::new()
    $font = $null
    try {
        $form.Text = 'LayerExplode - 编辑 Layers.txt（关闭后继续）'
        $form.StartPosition = [System.Windows.Forms.FormStartPosition]::CenterScreen
        $form.ClientSize = [System.Drawing.Size]::new(1000, 620)
        $form.MinimumSize = [System.Drawing.Size]::new(680, 430)
        $form.AutoScaleMode = [System.Windows.Forms.AutoScaleMode]::Font

        $font = [System.Drawing.Font]::new('Consolas', [single]12.0)
        $editor.Multiline = $true
        $editor.AcceptsReturn = $true
        $editor.AcceptsTab = $true
        $editor.ScrollBars = [System.Windows.Forms.ScrollBars]::Both
        $editor.WordWrap = $false
        $editor.Dock = [System.Windows.Forms.DockStyle]::Fill
        $editor.Font = $font
        $editor.Text = $content

        $footer.Dock = [System.Windows.Forms.DockStyle]::Bottom
        $footer.Height = 58
        $hint.Text = '从上到下 = 图层顺序；行首 > = 主图层。关闭窗口自动保存并继续。'
        $hint.AutoSize = $false
        $hint.Dock = [System.Windows.Forms.DockStyle]::Fill
        $hint.TextAlign = [System.Drawing.ContentAlignment]::MiddleLeft
        $hint.Padding = [System.Windows.Forms.Padding]::new(12, 0, 0, 0)
        $done.Text = '保存并继续'
        $done.Width = 130
        $done.Dock = [System.Windows.Forms.DockStyle]::Right
        $done.add_Click({ param($sender, $eventArgs) $sender.FindForm().Close() })

        $footer.Controls.Add($hint)
        $footer.Controls.Add($done)
        $form.Controls.Add($editor)
        $form.Controls.Add($footer)
        $form.Tag = [pscustomobject]@{ Path = $ManifestPath; Editor = $editor }

        $form.add_FormClosing({
            param($sender, $eventArgs)
            try {
                # Ctrl+S or closing with X both persist to the real TXT file.
                $encoding = [System.Text.UTF8Encoding]::new($true)
                [System.IO.File]::WriteAllText($sender.Tag.Path, $sender.Tag.Editor.Text, $encoding)
            }
            catch {
                $eventArgs.Cancel = $true
                [System.Windows.Forms.MessageBox]::Show(
                    "保存 Layers.txt 失败：$($_.Exception.Message)",
                    'LayerExplode',
                    [System.Windows.Forms.MessageBoxButtons]::OK,
                    [System.Windows.Forms.MessageBoxIcon]::Error
                ) | Out-Null
            }
        })
        $editor.add_KeyDown({
            param($sender, $eventArgs)
            if ($eventArgs.Control -and $eventArgs.KeyCode -eq [System.Windows.Forms.Keys]::S) {
                $eventArgs.SuppressKeyPress = $true
                try {
                    $data = $sender.FindForm().Tag
                    [System.IO.File]::WriteAllText($data.Path, $data.Editor.Text, [System.Text.UTF8Encoding]::new($true))
                }
                catch {
                    [System.Windows.Forms.MessageBox]::Show(
                        "保存 Layers.txt 失败：$($_.Exception.Message)", 'LayerExplode'
                    ) | Out-Null
                }
            }
        })
        Write-Host '已打开图层信息编辑窗口。编辑结束后直接关闭或点“保存并继续”。'
        [void]$form.ShowDialog()
    }
    finally {
        if ($null -ne $font) { $font.Dispose() }
        $form.Dispose()
    }
    Write-Host '编辑窗口已关闭，重新读取最新 Layers.txt。' -ForegroundColor Green
}

function Read-Layers {
    param([string]$Folder)
    $manifest = Join-Path $Folder $script:ManifestName
    $strictUtf8 = [System.Text.UTF8Encoding]::new($false, $true)
    try {
        $lines = [System.IO.File]::ReadAllLines($manifest, $strictUtf8)
    }
    catch {
        throw '读取 Layers.txt 失败。请将 TXT 保存为 UTF-8 编码。'
    }

    $layers = New-Object 'System.Collections.Generic.List[object]'
    $seen = @{}
    $lineNumber = 0
    $mainCount = 0
    $mainIndex = -1

    foreach ($raw in $lines) {
        $lineNumber++
        $line = $raw.Trim()
        if ($line.Length -eq 0 -or $line.StartsWith('#')) { continue }

        $isMain = $false
        if ($line.StartsWith('>')) {
            $isMain = $true
            $line = $line.Substring(1).Trim()
        }
        elseif ($line.StartsWith('->')) {
            # Compatibility with existing Layers.txt files from earlier versions.
            $isMain = $true
            $line = $line.Substring(2).Trim()
        }
        elseif ($line.StartsWith('=>')) {
            $isMain = $true
            $line = $line.Substring(2).Trim()
        }
        elseif ($line.StartsWith('→')) {
            $isMain = $true
            $line = $line.Substring(1).Trim()
        }

        $separatorIndex = $line.IndexOf('|')
        if ($separatorIndex -ge 0) {
            $fileName = $line.Substring(0, $separatorIndex).Trim()
            $label = $line.Substring($separatorIndex + 1).Trim()
        }
        else {
            $fileName = $line
            $label = [System.IO.Path]::GetFileNameWithoutExtension($fileName)
        }

        if ([string]::IsNullOrWhiteSpace($fileName)) {
            throw "Layers.txt 第 $lineNumber 行缺少图片文件名。"
        }
        if ([System.IO.Path]::GetFileName($fileName) -cne $fileName) {
            throw "Layers.txt 第 $lineNumber 行请只填写文件名，不要填写子目录或完整路径。"
        }
        if ($fileName -ieq $script:OutputName -or $fileName -ieq 'Exploded_Layers.__writing__.png') {
            throw 'Layers.txt 不能把生成结果当作输入图片。'
        }
        if ([System.IO.Path]::GetExtension($fileName) -notmatch '^\.(png|jpg|jpeg)$') {
            throw "不支持的图片格式：$fileName（只支持 PNG、JPG、JPEG）。"
        }
        if ($seen.ContainsKey($fileName)) {
            throw "Layers.txt 中重复列出了：$fileName"
        }
        $seen[$fileName] = $true
        $fullPath = Join-Path $Folder $fileName
        if (-not [System.IO.File]::Exists($fullPath)) {
            throw "找不到图片：$fileName（Layers.txt 第 $lineNumber 行）。"
        }

        $layers.Add([pscustomobject]@{
            FileName = $fileName
            FilePath = $fullPath
            Label = $label
            Width = 0
            Height = 0
            IsMain = $isMain
        })

        if ($isMain) {
            $mainCount++
            $mainIndex = $layers.Count - 1
        }
    }

    if ($layers.Count -eq 0) { throw 'Layers.txt 没有有效的图层记录。' }
    if ($mainCount -gt 1) { throw 'Layers.txt 只能有一个主图层（行首 > 标记）。' }
    if ($mainIndex -lt 0) {
        $mainIndex = $layers.Count - 1
        $layers[$mainIndex].IsMain = $true
    }

    return [pscustomobject]@{
        Layers = $layers.ToArray()
        MainIndex = $mainIndex
    }
}

function Inspect-Layers {
    param([object[]]$Layers, [int]$MainIndex)
    Add-Type -AssemblyName System.Drawing

    foreach ($layer in $Layers) {
        $image = $null
        try {
            $image = [System.Drawing.Image]::FromFile($layer.FilePath)
            $layer.Width = $image.Width
            $layer.Height = $image.Height
            if ($layer.Width -le 0 -or $layer.Height -le 0) {
                throw "图片尺寸异常：$($layer.FileName)"
            }
        }
        finally {
            if ($null -ne $image) { $image.Dispose() }
        }
    }

    $base = $Layers[$MainIndex]
    $aspect = [double]$base.Width / [double]$base.Height
    if ($aspect -le 0.0) {
        throw "主图层比例异常：$($base.FileName)"
    }

    return [pscustomobject]@{
        BaseFileName = $base.FileName
        BaseWidth = $base.Width
        BaseHeight = $base.Height
        BaseAspect = $aspect
    }
}

function Get-CoverSourceRect {
    param(
        [int]$ImageWidth,
        [int]$ImageHeight,
        [double]$TargetAspect
    )

    $imageAspect = [double]$ImageWidth / [double]$ImageHeight
    if ([Math]::Abs($imageAspect - $TargetAspect) -lt 0.000001) {
        return [System.Drawing.RectangleF]::new(0.0, 0.0, [single]$ImageWidth, [single]$ImageHeight)
    }

    if ($imageAspect -gt $TargetAspect) {
        $cropWidth = [double]$ImageHeight * $TargetAspect
        $cropX = ([double]$ImageWidth - $cropWidth) / 2.0
        return [System.Drawing.RectangleF]::new([single]$cropX, 0.0, [single]$cropWidth, [single]$ImageHeight)
    }
    else {
        $cropHeight = [double]$ImageWidth / $TargetAspect
        $cropY = ([double]$ImageHeight - $cropHeight) / 2.0
        return [System.Drawing.RectangleF]::new(0.0, [single]$cropY, [single]$ImageWidth, [single]$cropHeight)
    }
}

function Initialize-TextRenderer {
    # C# uses only the .NET Framework libraries already used by this script.
    # A real, local alpha-mask blur avoids a hard outline or a rectangular shadow.
    if ('LayerExplodeTextV112' -as [type]) { return }
    Add-Type -AssemblyName System.Drawing
    Add-Type -ReferencedAssemblies 'System.Drawing.dll' -TypeDefinition @'
using System;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.Drawing.Text;
using System.Runtime.InteropServices;

public static class LayerExplodeTextV112 {
    private static double Sigma(float size) { return Math.Max(0.9, size * 0.036); }
    private static int Spread(float size) { return Math.Max(1, (int)Math.Round(size * 0.018)); }
    private static int Radius(float size) { return (int)Math.Ceiling(3.0 * Sigma(size)); }
    public static int Padding(float size) { return Radius(size) + Spread(size) + 4; }

    public static void Draw(Graphics target, string text, Font font, StringFormat format,
                            int x, int y, int width, int height) {
        int pad = Padding(font.Size), w = width + 2 * pad, h = height + 2 * pad;
        using (Bitmap ink = new Bitmap(w, h, PixelFormat.Format32bppArgb))
        using (Bitmap halo = new Bitmap(w, h, PixelFormat.Format32bppArgb)) {
            // Match the target DPI and use grayscale anti-aliasing, not ClearType.
            ink.SetResolution(target.DpiX, target.DpiY);
            halo.SetResolution(target.DpiX, target.DpiY);
            using (Graphics g = Graphics.FromImage(ink))
            using (SolidBrush b = new SolidBrush(Color.FromArgb(255,245,247,250))) {
                g.Clear(Color.Transparent);
                g.TextRenderingHint = TextRenderingHint.AntiAliasGridFit;
                g.DrawString(text, font, b, (float)pad, (float)pad, format);
            }
            Rectangle rect = new Rectangle(0,0,w,h);
            byte[] a = new byte[w*h];
            byte[] row = new byte[w*4];
            BitmapData data = ink.LockBits(rect, ImageLockMode.ReadOnly, PixelFormat.Format32bppArgb);
            try {
                for (int j=0;j<h;j++) {
                    Marshal.Copy(IntPtr.Add(data.Scan0,j*data.Stride),row,0,row.Length);
                    for (int i=0;i<w;i++) a[j*w+i]=row[i*4+3];
                }
            } finally { ink.UnlockBits(data); }
            int spread = Spread(font.Size), r = Radius(font.Size);
            double sigma = Sigma(font.Size);
            // Small dilation followed by a normalized separable Gaussian blur.
            // Dilation strengthens the immediate outside edge, the blur softens it.
            byte[] d = new byte[a.Length];
            for (int j=0;j<h;j++) for (int i=0;i<w;i++) {
                int m=0;
                for (int k=-spread;k<=spread;k++) {
                    int z=i+k; if (z>=0 && z<w) m=Math.Max(m,a[j*w+z]);
                }
                d[j*w+i]=(byte)m;
            }
            for (int j=0;j<h;j++) for (int i=0;i<w;i++) {
                int m=0;
                for (int k=-spread;k<=spread;k++) {
                    int z=j+k; if (z>=0 && z<h) m=Math.Max(m,d[z*w+i]);
                }
                a[j*w+i]=(byte)m;
            }
            double[] kernel = new double[2*r+1]; double sum=0;
            for (int k=-r;k<=r;k++) { double v=Math.Exp(-k*k/(2*sigma*sigma)); kernel[k+r]=v; sum+=v; }
            for (int k=0;k<kernel.Length;k++) kernel[k]/=sum;
            float[] tmp = new float[a.Length];
            for (int j=0;j<h;j++) for (int i=0;i<w;i++) {
                double v=0;
                for (int k=-r;k<=r;k++) { int z=i+k; if (z>=0 && z<w) v+=a[j*w+z]*kernel[k+r]; }
                tmp[j*w+i]=(float)v;
            }
            data=halo.LockBits(rect, ImageLockMode.WriteOnly, PixelFormat.Format32bppArgb);
            try {
                for (int j=0;j<h;j++) {
                    for (int i=0;i<w;i++) {
                        double v=0;
                        for (int k=-r;k<=r;k++) { int z=j+k; if (z>=0 && z<h) v+=tmp[z*w+i]*kernel[k+r]; }
                        int q=i*4;
                        // Straight-alpha BGRA; blackish neutral halo, no opaque background.
                        row[q]=27; row[q+1]=23; row[q+2]=20;
                        row[q+3]=(byte)Math.Min(224,Math.Round(v*0.88));
                    }
                    Marshal.Copy(row,0,IntPtr.Add(data.Scan0,j*data.Stride),row.Length);
                }
            } finally { halo.UnlockBits(data); }
            target.DrawImageUnscaled(halo,x-pad,y-pad);
            target.DrawImageUnscaled(ink,x-pad,y-pad);
        }
    }
}
'@
}

function Get-BaseGeometry {
    param([double]$AspectRatio, [int]$Count, [int]$MainIndex)
    $W = [double]$script:CanvasWidth
    $H = [double]$script:CanvasHeight
    $relativeAspect = $AspectRatio / (2.0 / 3.0)
    $rawUX = 900.0 * $relativeAspect
    $rawUY = 295.0 * $relativeAspect
    $rawVX = -1020.0
    $rawVY = 655.0
    $fit = [Math]::Min(($W * 0.455) / ($rawUX - $rawVX), ($H * 0.235) / ($rawUY + $rawVY))
    $sheetHeight = ($rawUY + $rawVY) * $fit
    $gapUnits = [double]([Math]::Max(0, $Count - 1))
    if ($MainIndex -lt ($Count - 1)) { $gapUnits += 0.18 }
    $availableHeight = $H * 0.86
    $step = if ($gapUnits -gt 0) { [Math]::Min($H * 0.155, ($availableHeight - $sheetHeight) / $gapUnits) } else { 0.0 }
    $fontSize = if ($Count -gt 1) { [Math]::Min($H * 0.022, [Math]::Max(34.0, $step * 0.22)) } else { $H * 0.022 }
    return [pscustomobject]@{
        RawUX=$rawUX; RawUY=$rawUY; RawVX=$rawVX; RawVY=$rawVY; Fit=$fit
        SheetHeight=$sheetHeight; GapUnits=$gapUnits; AvailableHeight=$availableHeight
        DefaultStep=[int][Math]::Floor($step); DefaultGap=[int][Math]::Round($W * 0.038)
        DefaultFont=[int][Math]::Floor($fontSize)
    }
}

function New-LabelFont {
    param([int]$Size)
    return [System.Drawing.Font]::new('Microsoft YaHei', [single]$Size, [System.Drawing.FontStyle]::Regular, [System.Drawing.GraphicsUnit]::Pixel)
}

function Get-LabelMetrics {
    param([object[]]$Layers, [int]$FontSize)
    $bm = $null; $g = $null; $font = $null; $format = $null
    try {
        $bm = [System.Drawing.Bitmap]::new(1, 1, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
        $g = [System.Drawing.Graphics]::FromImage($bm)
        $g.TextRenderingHint = [System.Drawing.Text.TextRenderingHint]::AntiAliasGridFit
        $format = [System.Drawing.StringFormat]::new()
        $format.FormatFlags = [System.Drawing.StringFormatFlags]::NoWrap
        $font = New-LabelFont -Size $FontSize
        $pad = [LayerExplodeTextV112]::Padding([single]$FontSize)
        $items = New-Object 'System.Collections.Generic.List[object]'
        foreach ($layer in $Layers) {
            if ([string]::IsNullOrEmpty($layer.Label)) { $items.Add($null); continue }
            $m = $g.MeasureString([string]$layer.Label, $font, [System.Drawing.PointF]::new(0, 0), $format)
            $items.Add([pscustomobject]@{ Width=[int][Math]::Ceiling($m.Width); Height=[int][Math]::Ceiling($m.Height) })
        }
        return [pscustomobject]@{ Items=$items.ToArray(); Pad=$pad }
    }
    finally {
        if ($null -ne $format) { $format.Dispose() }
        if ($null -ne $font) { $font.Dispose() }
        if ($null -ne $g) { $g.Dispose() }
        if ($null -ne $bm) { $bm.Dispose() }
    }
}

function New-CompositionLayout {
    param([object[]]$Layers, [int]$MainIndex, $Base, [int]$Step, [int]$TextGap, [int]$FontSize)
    $W = [double]$script:CanvasWidth; $H = [double]$script:CanvasHeight
    $count = $Layers.Count
    # Preserve the previous sheet size unless the requested pitch needs more space.
    # Never silently compress the requested pitch or the requested font size.
    $fit = [double]$Base.Fit
    if ($count -gt 1) {
        if ($Step -lt 1) { throw [System.ArgumentException]::new('有多张图片时，层间距必须大于 0。') }
        $heightLeft = $Base.AvailableHeight - $Base.GapUnits * $Step
        if ($heightLeft -lt $Base.SheetHeight * 0.35) {
            $maxStep = [int][Math]::Floor(($Base.AvailableHeight - $Base.SheetHeight * 0.35) / $Base.GapUnits)
            throw [System.ArgumentException]::new("层间距过大，会使图层过小；当前最多可设为 $maxStep px。")
        }
        $fit = [Math]::Min($fit, $heightLeft / ($Base.RawUY + $Base.RawVY))
    }
    $ux = $Base.RawUX * $fit; $uy = $Base.RawUY * $fit
    $vx = $Base.RawVX * $fit; $vy = $Base.RawVY * $fit
    $sheetHeight = $uy + $vy
    $positions = New-Object 'System.Collections.Generic.List[double]'
    $positions.Add(0.0)
    $currentY = 0.0
    for ($i = 1; $i -lt $count; $i++) {
        $currentY += $(if (($i - 1) -eq $MainIndex) { $Step * 1.18 } else { $Step })
        $positions.Add($currentY)
    }
    $startY = ($H - $sheetHeight - $currentY) / 2.0
    $centerX = $W * 0.695
    $upperLeftX = $centerX - ($ux + $vx) / 2.0
    $stackLeft = $upperLeftX + $vx
    $metrics = Get-LabelMetrics -Layers $Layers -FontSize $FontSize
    $pad = $metrics.Pad
    # Text gap is the distance from the padded label region to the leftmost sheet edge.
    $labelRight = [int][Math]::Floor($stackLeft - $TextGap - $pad)
    $previousBottom = -1.0
    $labels = New-Object 'System.Collections.Generic.List[object]'
    for ($i = 0; $i -lt $count; $i++) {
        $m = $metrics.Items[$i]
        if ($null -eq $m) { $labels.Add($null); continue }
        $x = $labelRight - $m.Width
        $centerY = $startY + $positions[$i] + $sheetHeight * 0.52
        $y = [int][Math]::Round($centerY - $m.Height / 2.0)
        if (($x - $pad) -lt ($W * 0.04)) {
            throw [System.ArgumentException]::new("标签过宽或文字与图层间距过大（$($Layers[$i].Label)）；请减小字号或文字间距。")
        }
        if (($y - $pad) -lt 8 -or ($y + $m.Height + $pad) -gt ($H - 8)) {
            throw [System.ArgumentException]::new('文字超出画布，请减小字号或层间距。')
        }
        if (($y - $pad) -lt $previousBottom) {
            throw [System.ArgumentException]::new('相邻标签将重叠，请增大层间距或减小字号。')
        }
        $previousBottom = $y + $m.Height + $pad
        $labels.Add([pscustomobject]@{ X=$x; Y=$y; Width=$m.Width; Height=$m.Height })
    }
    return [pscustomobject]@{
        UX=$ux; UY=$uy; VX=$vx; VY=$vy; SheetHeight=$sheetHeight; Positions=$positions.ToArray()
        StartY=$startY; UpperLeftX=$upperLeftX; Labels=$labels.ToArray()
        Step=$Step; TextGap=$TextGap; FontSize=$FontSize; SheetScale=$fit / $Base.Fit
    }
}

function Read-LayoutNumber {
    param([string]$Name, [int]$Default, [int]$Min, [int]$Max)
    while ($true) {
        $raw = Read-Host "$Name（px，$Min-$Max；回车=$Default）"
        if ([string]::IsNullOrWhiteSpace($raw)) { return $Default }
        $value = 0
        if ([int]::TryParse($raw.Trim(), [ref]$value) -and $value -ge $Min -and $value -le $Max) { return $value }
        Write-Host "请输入 $Min 到 $Max 之间的整数。" -ForegroundColor Yellow
    }
}

function Get-CompositionLayout {
    param([object[]]$Layers, [int]$MainIndex, [double]$AspectRatio)
    Initialize-TextRenderer
    $base = Get-BaseGeometry -AspectRatio $AspectRatio -Count $Layers.Count -MainIndex $MainIndex
    $step = $base.DefaultStep; $gap = $base.DefaultGap; $size = $base.DefaultFont
    $maxStep = if ($base.GapUnits -gt 0) { [int][Math]::Floor(($base.AvailableHeight - $base.SheetHeight * 0.35) / $base.GapUnits) } else { 0 }
    if ($Layers.Count -gt 1 -and $maxStep -lt 1) { throw '图层数量太多，无法排入当前画布。' }
    if ($Layers.Count -gt 1) { $step = [Math]::Max(1, $step) }
    # Automatic defaults: a uniform font may shrink for very long/dense labels.
    $layout = $null; $defaultError = ''
    while ($size -ge 12) {
        try {
            $layout = New-CompositionLayout -Layers $Layers -MainIndex $MainIndex -Base $base -Step $step -TextGap $gap -FontSize $size
            break
        }
        catch [System.ArgumentException] { $defaultError = $_.Exception.Message; if ($size -eq 12) { break }; $size = [Math]::Max(12, $size - 2) }
    }
    if ($null -eq $layout) { $size = 12; Write-Host "自动排版需要调整：$defaultError" -ForegroundColor Yellow }
    Write-Host ''
    Write-Host '排版参数（以 3840×3840 成图像素为单位）' -ForegroundColor Cyan
    Write-Host ("  图层纵向距离：{0} px（相邻图层同一角点的纵向位移）" -f $step)
    Write-Host ("  文字与图层距离：{0} px（水平）" -f $gap)
    Write-Host ("  字号：{0} px" -f $size)
    if ($null -ne $layout) {
        $choice = Read-EnterOrSpace -Prompt '回车：使用以上参数    空格：手动调整  '
        if ($choice -eq 'Enter') { return $layout }
    }
    while ($true) {
        if ($Layers.Count -gt 1) { $step = Read-LayoutNumber -Name '图层纵向距离' -Default ([Math]::Max(1,$step)) -Min 1 -Max $maxStep }
        else { $step = 0; Write-Host '只有一层，纵向距离不适用。' }
        $gap = Read-LayoutNumber -Name '文字与图层距离' -Default $gap -Min 0 -Max ([int]($script:CanvasWidth * 0.5))
        $size = Read-LayoutNumber -Name '字号' -Default $size -Min 12 -Max 320
        try {
            $layout = New-CompositionLayout -Layers $Layers -MainIndex $MainIndex -Base $base -Step $step -TextGap $gap -FontSize $size
            return $layout
        }
        catch [System.ArgumentException] { Write-Host ('参数组合无法排版：' + $_.Exception.Message + ' 请重新调整。') -ForegroundColor Yellow }
    }
}

function Render-Composition {
    param(
        [object[]]$Layers,
        [int]$MainIndex,
        [double]$AspectRatio,
        [string]$OutputFolder,
        $Layout
    )
    $W = [int]$script:CanvasWidth
    $H = [int]$script:CanvasHeight
    $count = [int]$Layers.Count
    $ux = $Layout.UX; $uy = $Layout.UY
    $vx = $Layout.VX; $vy = $Layout.VY
    $startY = $Layout.StartY; $upperLeftX = $Layout.UpperLeftX
    $positions = $Layout.Positions
    if ($Layout.SheetScale -lt 0.999) {
        Write-Host ("为容纳指定层间距，单层尺寸自动调整为默认的 {0:P0}。" -f $Layout.SheetScale) -ForegroundColor Cyan
    }
    if ($count -gt 1 -and $Layout.Step -lt ($H * 0.075)) {
        Write-Host '提示：当前图层间距较小，交叠区域可能较多。' -ForegroundColor Yellow
    }
    $bitmap = $null
    $graphics = $null
    $font = $null
    $sheetBrush = $null
    $edgePen = $null
    $topEdgePen = $null
    $format = $null
    # Rendering is independent of the input image folder.
    # Default input 'i' exports beside the scripts; external input exports in-place.
    $tempPath = Join-Path $OutputFolder 'Exploded_Layers.__writing__.png'
    $finalPath = Join-Path $OutputFolder $script:OutputName

    try {
        $bitmap = [System.Drawing.Bitmap]::new($W, $H, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
        $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
        $graphics.Clear([System.Drawing.Color]::Transparent)
        $graphics.CompositingMode = [System.Drawing.Drawing2D.CompositingMode]::SourceOver
        $graphics.CompositingQuality = [System.Drawing.Drawing2D.CompositingQuality]::HighQuality
        $graphics.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
        $graphics.PixelOffsetMode = [System.Drawing.Drawing2D.PixelOffsetMode]::HighQuality
        $graphics.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
        $graphics.TextRenderingHint = [System.Drawing.Text.TextRenderingHint]::AntiAliasGridFit
        # A neutral sheet acts as a directional filter: an upper sheet dims lower ones.
        # DrawImage is SourceOver, painted bottom-to-top. Ink and sheet should NOT be
        # separately flattened onto an opaque temporary background.
        $sheetBrush = [System.Drawing.SolidBrush]::new([System.Drawing.Color]::FromArgb(66, 205, 212, 227))
        # Fine perimeter edges make the front/back order readable at intersections.
        $edgePen = [System.Drawing.Pen]::new([System.Drawing.Color]::FromArgb(100, 48, 56, 74), [single]2.4)
        $topEdgePen = [System.Drawing.Pen]::new([System.Drawing.Color]::FromArgb(100, 244, 247, 251), [single]1.8)

        for ($i = $count - 1; $i -ge 0; $i--) {
            $layer = $Layers[$i]
            $y = $startY + $positions[$i]
            $points = [System.Drawing.PointF[]]@(
                [System.Drawing.PointF]::new([single]$upperLeftX, [single]$y),
                [System.Drawing.PointF]::new([single]($upperLeftX + $ux), [single]($y + $uy)),
                [System.Drawing.PointF]::new([single]($upperLeftX + $vx), [single]($y + $vy))
            )

            if ($i -lt $MainIndex) {
                $fourth = [System.Drawing.PointF]::new([single]($upperLeftX + $ux + $vx), [single]($y + $uy + $vy))
                $outline = [System.Drawing.PointF[]]@($points[0], $points[1], $fourth, $points[2])
                $graphics.FillPolygon($sheetBrush, $outline)
            }

            $img = $null
            $attributes = $null
            try {
                $img = [System.Drawing.Image]::FromFile($layer.FilePath)
                $opacity = if ($i -lt $MainIndex) { 0.68 } else { 1.0 }
                $matrix = [System.Drawing.Imaging.ColorMatrix]::new()
                $matrix.Matrix33 = [single]$opacity
                $attributes = [System.Drawing.Imaging.ImageAttributes]::new()
                $attributes.SetColorMatrix($matrix)
                $source = Get-CoverSourceRect -ImageWidth $img.Width -ImageHeight $img.Height -TargetAspect $AspectRatio
                $graphics.DrawImage($img, $points, $source, [System.Drawing.GraphicsUnit]::Pixel, $attributes)
            }
            finally {
                if ($null -ne $attributes) { $attributes.Dispose() }
                if ($null -ne $img) { $img.Dispose() }
            }
            if ($i -lt $MainIndex) {
                # Occlusion cues must be painted AFTER this layer's image, so that
                # the next (higher) layer naturally covers the previous outline.
                $graphics.DrawPolygon($edgePen, $outline)
                $graphics.DrawLine($topEdgePen, $points[0], $points[1])
            }
            $completed = $count - $i
            $percent = [int][Math]::Round(($completed * 100.0) / $count)
            Write-Host -NoNewline ("`r绘制图层：{0}/{1} ({2}%)  " -f $completed, $count, $percent)
        }
        Write-Host ''

        $format = [System.Drawing.StringFormat]::new()
        $format.FormatFlags = [System.Drawing.StringFormatFlags]::NoWrap
        $font = New-LabelFont -Size $Layout.FontSize
        for ($i = 0; $i -lt $count; $i++) {
            $placement = $Layout.Labels[$i]
            if ($null -ne $placement) {
                [LayerExplodeTextV112]::Draw($graphics, [string]$Layers[$i].Label, $font, $format,
                    [int]$placement.X, [int]$placement.Y, [int]$placement.Width, [int]$placement.Height)
            }
            $percent = [int][Math]::Round((($i + 1) * 100.0) / $count)
            Write-Host -NoNewline ("`r绘制文字及晕影：{0}/{1} ({2}%)  " -f ($i + 1), $count, $percent)
        }
        Write-Host ''
        Write-Host '正在保存透明 PNG…'

        if ([System.IO.File]::Exists($tempPath)) {
            [System.IO.File]::Delete($tempPath)
        }
        $bitmap.Save($tempPath, [System.Drawing.Imaging.ImageFormat]::Png)
    }
    finally {
        if ($null -ne $format) { $format.Dispose() }
        if ($null -ne $font) { $font.Dispose() }
        if ($null -ne $sheetBrush) { $sheetBrush.Dispose() }
        if ($null -ne $edgePen) { $edgePen.Dispose() }
        if ($null -ne $topEdgePen) { $topEdgePen.Dispose() }
        if ($null -ne $graphics) { $graphics.Dispose() }
        if ($null -ne $bitmap) { $bitmap.Dispose() }
    }

    Move-Item -LiteralPath $tempPath -Destination $finalPath -Force
    Write-Host "生成完成：$finalPath" -ForegroundColor Green
    Write-Host ("画布：{0}×{1} / 透明 PNG / 图层数：{2} / 主图层：{3}" -f $W, $H, $count, $Layers[$MainIndex].FileName)
    Write-Host ("排版：层间距 {0} px / 文字间距 {1} px / 字号 {2} px" -f $Layout.Step, $Layout.TextGap, $Layout.FontSize)
}

try {
    Write-Host "LayerExplode $script:Version"
    $folder = Get-StartupFolder -Requested $InputDir
    if ([string]::IsNullOrEmpty($folder)) {
        Write-Host '已取消。'
        exit 0
    }
    Write-Host "素材目录：$folder"

    # Keep input routing and output routing separate. Check the actual selected
    # directory, so drag-dropping 'i' also gets the expected main-folder output.
    $defaultInputPath = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot 'i')).TrimEnd([char[]]@('\', '/'))
    $selectedInputPath = [System.IO.Path]::GetFullPath($folder).TrimEnd([char[]]@('\', '/'))
    $isDefaultInput = [string]::Equals($selectedInputPath, $defaultInputPath, [System.StringComparison]::OrdinalIgnoreCase)
    if ($isDefaultInput) {
        $outputFolder = $PSScriptRoot
    }
    else {
        $outputFolder = $folder
    }
    Write-Host "成品目录：$outputFolder" -ForegroundColor Cyan

    $manifestPath = Join-Path $folder $script:ManifestName
    $newManifest = Ensure-Manifest -Folder $folder
    if ($newManifest) {
        Write-Host ''
        Write-Host '尚无 Layers.txt：已根据图片自动生成清单。' -ForegroundColor Cyan
        Write-Host '最后一行已带 > 标记。请调整图层顺序和文字，关闭编辑窗口即可继续运行。'
        Edit-Manifest -ManifestPath $manifestPath
    }
    else {
        Show-ManifestPreview -ManifestPath $manifestPath
        Write-Host ''
        $choice = Read-EnterOrSpace -Prompt '回车：使用当前清单    空格：打开清单编辑  '
        if ($choice -eq 'Space') {
            Edit-Manifest -ManifestPath $manifestPath
            Show-ManifestPreview -ManifestPath $manifestPath
        }
    }

    # Important: parse only AFTER the editor has fully closed and saved.
    $parsed = Read-Layers -Folder $folder
    $layers = @($parsed.Layers)
    $mainIndex = [int]$parsed.MainIndex
    $baseInfo = Inspect-Layers -Layers $layers -MainIndex $mainIndex
    Write-Host ("读取完成：{0} 层；主图层：{1}（{2}×{3}，作为基准比例）" -f $layers.Count, $baseInfo.BaseFileName, $baseInfo.BaseWidth, $baseInfo.BaseHeight)
    $layout = Get-CompositionLayout -Layers $layers -MainIndex $mainIndex -AspectRatio $baseInfo.BaseAspect
    Render-Composition -Layers $layers -MainIndex $mainIndex -AspectRatio $baseInfo.BaseAspect -OutputFolder $outputFolder -Layout $layout
    exit 0
}
catch {
    Write-Host ''
    Write-Host ('错误：' + $_.Exception.Message) -ForegroundColor Red
    if ($_.Exception.InnerException) {
        Write-Host ('内部原因：' + $_.Exception.InnerException.Message) -ForegroundColor DarkYellow
    }
    exit 1
}
