namespace Deskport.Core;

/// <summary>
/// Adaptive quality: counts frames the network couldn't take in time and scales the bitrate down fast and
/// back up slowly (AIMD). The user's quality setting is the ceiling. Same rules as Shared/RateController.swift.
/// Not thread-safe.
/// </summary>
public sealed class RateController
{
    public const double Window = 1, Floor = 0.2, CutFactor = 0.7, RaiseStep = 0.1, Calm = 4, Congested = 0.1;

    /// <summary>0.2…1, multiplied with the quality's bitrate.</summary>
    public double Level { get; private set; } = 1;
    private int _sent, _late;
    private double _windowStart;
    private double _lastDown = double.NegativeInfinity;

    public RateController(double now) { _windowStart = now; }

    /// <summary>Records one frame (late = it had to wait for the network). Returns true when Level changed.</summary>
    public bool Frame(bool late, double now)
    {
        if (late) _late++; else _sent++;
        if (now - _windowStart < Window - 1e-6) return false;
        var total = _sent + _late;
        var share = total > 0 ? (double)_late / total : 0;
        _sent = 0; _late = 0; _windowStart = now;
        var old = Level;
        if (share >= Congested)
        {
            Level = Math.Max(Floor, Level * CutFactor);
            _lastDown = now;
        }
        else if (share == 0 && now - _lastDown >= Calm)
        {
            Level = Math.Min(1, Level + RaiseStep);
        }
        return Level != old;
    }

    /// <summary>A new stream: clear the counters and start no lower than half.</summary>
    public void Restart(double now)
    {
        Level = Math.Max(Level, 0.5);
        _sent = 0; _late = 0; _windowStart = now; _lastDown = double.NegativeInfinity;
    }
}
