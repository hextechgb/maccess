using System.Buffers.Binary;

namespace Deskport.Core;

/// <summary>One encoded video frame, ready for the wire.</summary>
public sealed class AccessUnit
{
    public List<byte[]> Nals { get; } = new();
    public byte[]? Sps { get; set; }
    public byte[]? Pps { get; set; }
    public bool IsKeyframe => Nals.Any(n => H264.NalType(n) == 5);
    public bool HasPicture => Nals.Any(n => H264.IsVcl(H264.NalType(n)));

    /// <summary>Picture NAL units as 4-byte big-endian length-prefixed (AVCC).</summary>
    public byte[] ToAvcc()
    {
        var result = new byte[Nals.Sum(n => n.Length + 4)];
        var offset = 0;
        foreach (var nal in Nals)
        {
            BinaryPrimitives.WriteUInt32BigEndian(result.AsSpan(offset), (uint)nal.Length);
            nal.CopyTo(result, offset + 4);
            offset += nal.Length + 4;
        }
        return result;
    }

    /// <summary>videoFrame payload: [flags][Int64 BE pts µs][AVCC].</summary>
    public byte[] ToFramePayload(long ptsMicros)
    {
        var avcc = ToAvcc();
        var payload = new byte[9 + avcc.Length];
        payload[0] = (byte)(IsKeyframe ? 1 : 0);
        BinaryPrimitives.WriteInt64BigEndian(payload.AsSpan(1), ptsMicros);
        avcc.CopyTo(payload, 9);
        return payload;
    }
}

public static class H264
{
    public static int NalType(byte[] nal) => nal.Length > 0 ? nal[0] & 0x1F : -1;
    public static bool IsVcl(int type) => type is >= 1 and <= 5;

    /// <summary>videoFormat payload: each parameter set as [UInt16 BE length][bytes].</summary>
    public static byte[] FormatPayload(byte[] sps, byte[] pps)
    {
        var result = new byte[4 + sps.Length + pps.Length];
        BinaryPrimitives.WriteUInt16BigEndian(result, (ushort)sps.Length);
        sps.CopyTo(result, 2);
        BinaryPrimitives.WriteUInt16BigEndian(result.AsSpan(2 + sps.Length), (ushort)pps.Length);
        pps.CopyTo(result, 4 + sps.Length);
        return result;
    }
}

/// <summary>Splits an Annex-B byte stream (00 00 01 / 00 00 00 01 start codes) into NAL units.</summary>
public sealed class AnnexBParser
{
    private byte[] _buffer = new byte[1 << 20];
    private int _length;

    public List<byte[]> Push(ReadOnlySpan<byte> data)
    {
        if (_length + data.Length > _buffer.Length)
            Array.Resize(ref _buffer, Math.Max(_buffer.Length * 2, _length + data.Length));
        data.CopyTo(_buffer.AsSpan(_length));
        _length += data.Length;

        var nals = new List<byte[]>();
        var starts = FindStartCodes();
        if (starts.Count < 2) { Compact(starts); return nals; }

        for (var i = 0; i < starts.Count - 1; i++)
        {
            var begin = starts[i] + 3;
            var end = starts[i + 1];
            while (end > begin && _buffer[end - 1] == 0) end--; // trailing zeros / 4-byte start code
            if (end > begin) nals.Add(_buffer[begin..end]);
        }
        Compact(new List<int> { starts[^1] });
        return nals;
    }

    /// <summary>Returns whatever is left as a final NAL (end of stream).</summary>
    public byte[]? Flush()
    {
        var starts = FindStartCodes();
        if (starts.Count == 0) { _length = 0; return null; }
        var begin = starts[^1] + 3;
        var nal = begin < _length ? _buffer[begin.._length] : null;
        _length = 0;
        return nal;
    }

    private List<int> FindStartCodes()
    {
        var result = new List<int>();
        for (var i = 0; i + 2 < _length; i++)
        {
            if (_buffer[i] == 0 && _buffer[i + 1] == 0 && _buffer[i + 2] == 1)
            {
                result.Add(i);
                i += 2;
            }
        }
        return result;
    }

    private void Compact(List<int> starts)
    {
        // Keep from the last start code (an unfinished NAL); drop junk before the first one.
        var keepFrom = starts.Count > 0 ? starts[^1] : Math.Max(0, _length - 3);
        if (keepFrom == 0) return;
        Buffer.BlockCopy(_buffer, keepFrom, _buffer, 0, _length - keepFrom);
        _length -= keepFrom;
    }
}

/// <summary>Groups NAL units into access units (frames). A frame is complete when the next one starts.</summary>
public sealed class AccessUnitAssembler
{
    private AccessUnit _current = new();
    private byte[]? _sps;
    private byte[]? _pps;

    /// <summary>Feeds one NAL; returns a finished frame when this NAL begins the next one.</summary>
    public AccessUnit? Add(byte[] nal)
    {
        var type = H264.NalType(nal);
        AccessUnit? finished = null;

        var startsNew = _current.HasPicture && (
            type is 9 or 7 or 8 or 6 ||
            (H264.IsVcl(type) && nal.Length > 1 && (nal[1] & 0x80) != 0)); // first_mb_in_slice == 0
        if (startsNew)
        {
            finished = _current;
            _current = new AccessUnit();
        }

        switch (type)
        {
            case 7: _sps = nal; _current.Sps = nal; break;
            case 8: _pps = nal; _current.Pps = nal; break;
            case 9: case 6: break; // AUD and SEI aren't needed by the decoder
            default:
                if (H264.IsVcl(type) || type > 5) _current.Nals.Add(nal);
                break;
        }
        if (finished is not null && finished.IsKeyframe)
        {
            finished.Sps ??= _sps;
            finished.Pps ??= _pps;
        }
        return finished;
    }

    public AccessUnit? Flush()
    {
        if (!_current.HasPicture) return null;
        var finished = _current;
        _current = new AccessUnit();
        if (finished.IsKeyframe) { finished.Sps ??= _sps; finished.Pps ??= _pps; }
        return finished;
    }
}
