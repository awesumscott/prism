namespace Prism;

/// <summary>Thrown for any negative status a prism_c export returns. Carries the raw status code so a
/// caller can branch on it (e.g. PrismStatus.Denied from a cap-gated Invoke).</summary>
public sealed class PrismException : Exception
{
    public PrismStatus Status { get; }
    public int RawCode { get; }

    public PrismException(int rawCode, string? message = null)
        : base(message ?? $"prism_c call failed: {DescribeRaw(rawCode)}")
    {
        RawCode = rawCode;
        Status = (PrismStatus)rawCode;
    }

    public PrismException(PrismStatus status, string? message = null)
        : base(message ?? $"prism_c call failed: {status}")
    {
        RawCode = (int)status;
        Status = status;
    }

    private static string DescribeRaw(int rawCode) =>
        Enum.IsDefined(typeof(PrismStatus), rawCode) ? ((PrismStatus)rawCode).ToString() : $"unknown({rawCode})";

    /// <summary>Throws a PrismException if <paramref name="code"/> is a negative PRISM_ERR_* status.
    /// PRISM_OK (0) and any non-negative value (a length, a count) pass through silently.</summary>
    public static void ThrowIfError(int code)
    {
        if (code < 0) throw new PrismException(code);
    }
}

/// <summary>Thrown when the loaded native library's prism_abi_version() major component does not match
/// PRISM_ABI_MAJOR in prism_c.h. A minor-version difference is NOT an error (c-abi.md §10a: "the C#
/// side gates on major, probing optional symbols for a newer minor") — this binding does not yet probe
/// any optional newer-minor symbol, so it only ever throws on a major mismatch.</summary>
public sealed class PrismAbiException : Exception
{
    public uint ActualMajor { get; }
    public uint ActualMinor { get; }
    public uint ExpectedMajor { get; }
    public uint ExpectedMinor { get; }

    public PrismAbiException(uint actualMajor, uint actualMinor, uint expectedMajor, uint expectedMinor = 0)
        : base($"prism_c ABI mismatch: native library reports {actualMajor}.{actualMinor}, this binding expects major {expectedMajor} and minor at least {expectedMinor}")
    {
        ExpectedMinor = expectedMinor;
        ActualMajor = actualMajor;
        ActualMinor = actualMinor;
        ExpectedMajor = expectedMajor;
    }
}
