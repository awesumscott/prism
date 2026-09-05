using System.Runtime.CompilerServices;

// Prism.Tests reaches into internal types (e.g. Native.PrismRunOptions, to assert its native-mirrored
// sizeof) that have no reason to be public API.
[assembly: InternalsVisibleTo("Prism.Tests")]
