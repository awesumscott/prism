namespace Prism;

/// <summary>Mirrors prism_c.h's PRISM_ERR_* tags (c-abi.md §7: every export returns a status code,
/// never a panic). PRISM_OK itself never surfaces as a status here — it means "no error".</summary>
public enum PrismStatus
{
    Null = -1,          // PRISM_ERR_NULL: a required pointer argument was NULL
    Kind = -2,          // PRISM_ERR_KIND: the handle is not the control kind this function expects
    Oom = -3,           // PRISM_ERR_OOM: allocation failed
    Arg = -4,           // PRISM_ERR_ARG: an argument was out of range
    Full = -5,          // PRISM_ERR_FULL: a fixed-capacity slot set is full (MAX_ACTIONS reached)
    State = -6,         // PRISM_ERR_STATE: call out of order (row_text before layout, run re-entered)
    Unsupported = -7,   // PRISM_ERR_UNSUPPORTED: the run mode is not available on this target
    Denied = -8,        // PRISM_ERR_DENIED: invoke — the caps presented do not satisfy the action's cap
    NotFound = -9,      // PRISM_ERR_NOT_FOUND: invoke — the control offers no action with that verb
    TooSmall = -10,     // PRISM_ERR_TOO_SMALL: an output buffer was too small
    Io = -11,           // PRISM_ERR_IO: a backend I/O failure
}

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

/// <summary>Thrown when the loaded native library's prism_abi_version() does not match the header
/// version this binding was written against (PRISM_ABI_VERSION in prism_c.h).</summary>
public sealed class PrismAbiException : Exception
{
    public uint ActualVersion { get; }
    public uint ExpectedVersion { get; }

    public PrismAbiException(uint actualVersion, uint expectedVersion)
        : base($"prism_c ABI version mismatch: native library reports {actualVersion}, this binding expects {expectedVersion}")
    {
        ActualVersion = actualVersion;
        ExpectedVersion = expectedVersion;
    }
}
