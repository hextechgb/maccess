namespace Deskport.Core;

public readonly record struct DisplayModeInfo(int Width, int Height, int RefreshHz);

/// <summary>
/// Picks a lower resolution that a phone shows legibly ("Fit the computer's screen to this phone").
/// Same shape as the current mode (no stretching), never higher. Mirrors Mac/DisplayFitter.swift.
/// </summary>
public static class DisplayFit
{
    /// <summary>Logical width (points) a phone reads comfortably: about 1.4x its long side, within 1024..1600.</summary>
    public static int TargetWidth(int phoneLongSide) => Math.Clamp((int)(phoneLongSide * 1.4), 1024, 1600);

    /// <param name="scale">Pixels per logical point (Windows: DPI / 96).</param>
    /// <returns>Index into <paramref name="modes"/>, or -1 to leave the display as it is.</returns>
    public static int Pick(DisplayModeInfo current, IReadOnlyList<DisplayModeInfo> modes, double scale, int phoneLongSide)
    {
        if (current.Width <= 0 || current.Height <= 0 || scale <= 0) return -1;
        var target = TargetWidth(phoneLongSide);
        if (current.Width / scale <= target * 1.1) return -1;
        var aspect = (double)current.Width / current.Height;
        var best = -1;
        var bestScore = double.MaxValue;
        for (var i = 0; i < modes.Count; i++)
        {
            var m = modes[i];
            if (m.Width >= current.Width || m.Width < 800 || m.Height <= 0) continue;
            if (Math.Abs((double)m.Width / m.Height - aspect) > 0.03) continue;
            var score = Math.Abs(m.Width / scale - target) - (m.RefreshHz == current.RefreshHz ? 10 : 0);
            if (score < bestScore) { bestScore = score; best = i; }
        }
        return best;
    }
}
