Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase

function Open-WindowMarkup([string]$Path) {
    $reader = [Xml.XmlReader]::Create($Path)
    try { return [Windows.Markup.XamlReader]::Load($reader) }
    finally { $reader.Dispose() }
}

function Enable-WindowSmokeTest($Window, [string]$ImagePath) {
    $capture = [Windows.Threading.DispatcherTimer]::new()
    $capture.Interval = [TimeSpan]::FromMilliseconds(450)
    $capture.Add_Tick({
        param($sender, $eventArgs)
        $sender.Stop()
        try {
            if ($ImagePath) {
                $Window.UpdateLayout()
                $content = $Window.Content
                $bitmap = [Windows.Media.Imaging.RenderTargetBitmap]::new(
                    [int][Math]::Ceiling($content.ActualWidth + $content.Margin.Left + $content.Margin.Right),
                    [int][Math]::Ceiling($content.ActualHeight + $content.Margin.Top + $content.Margin.Bottom),
                    96, 96, [Windows.Media.PixelFormats]::Pbgra32)
                $bitmap.Render($Window)
                $encoder = [Windows.Media.Imaging.PngBitmapEncoder]::new()
                $encoder.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($bitmap))
                $stream = [IO.File]::Create($ImagePath)
                try { $encoder.Save($stream) } finally { $stream.Dispose() }
            }
        } finally { $Window.Close() }
    }.GetNewClosure())
    $Window.Add_ContentRendered({ $capture.Start() }.GetNewClosure())
}
