using System.Text.Json;
using System.Text.Json.Serialization;

namespace BatteryTray.Core;

/// <summary>
/// Snapshot atomico do estado atual dos aparelhos conectados (%LOCALAPPDATA%\Joule\status.json),
/// pensado para consumidores locais somente-leitura como skins do Rainmeter.
/// Nao toca em nenhum hardware e nao faz rede: apenas serializa o resultado que o app acabou de exibir.
/// </summary>
public sealed class StatusSnapshot
{
    [JsonPropertyName("version")] public int Version { get; init; } = 1;
    [JsonPropertyName("updatedUtc")] public DateTime UpdatedUtc { get; init; }
    [JsonPropertyName("updatedLocal")] public string UpdatedLocal { get; init; } = "";
    [JsonPropertyName("threshold")] public int Threshold { get; init; }
    [JsonPropertyName("appExe")] public string AppExe { get; init; } = "";
    [JsonPropertyName("connectedCount")] public int ConnectedCount { get; init; }
    [JsonPropertyName("devices")] public List<StatusDevice> Devices { get; init; } = new();

    private static readonly JsonSerializerOptions Options = new() { WriteIndented = true };

    public static StatusSnapshot Build(RefreshResult result, Settings settings, DateTime? nowUtc = null, string? appExe = null)
    {
        DateTime now = nowUtc ?? DateTime.UtcNow;
        var rows = PanelView.MainRows(result.Devices, settings.LowBatteryThreshold, now);
        var devices = new List<StatusDevice>(rows.Count);
        foreach (var r in rows)
        {
            devices.Add(new StatusDevice
            {
                Key = r.Key,
                Name = r.Name,
                Kind = r.Kind.ToString().ToLowerInvariant(),
                Origin = Known.OriginLabel(r.Origin),
                ValueKind = r.ValueKind.ToString().ToLowerInvariant(),
                Percent = r.ValueKind == ValueKind.Percent ? r.Percent : null,
                BandCount = r.BandCount,
                BandLabel = r.BandLabel,
                IsLive = r.IsLive,
                IsStale = r.IsStale,
                IsLow = r.IsLow,
                IsFull = r.IsFull,
                Charging = r.ValueKind == ValueKind.Cable || !string.IsNullOrEmpty(r.ChargeText),
                ChargeText = r.ChargeText ?? "",
                Age = r.Age ?? "",
                Note = r.Note ?? "",
            });
        }

        DateTime when = result.WhenUtc == default ? now : result.WhenUtc;
        return new StatusSnapshot
        {
            Version = 1,
            UpdatedUtc = when,
            UpdatedLocal = when.ToLocalTime().ToString("HH:mm"),
            Threshold = settings.LowBatteryThreshold,
            AppExe = appExe ?? Environment.ProcessPath ?? "",
            ConnectedCount = devices.Count,
            Devices = devices,
        };
    }

    public string ToJson() => JsonSerializer.Serialize(this, Options);

    public static void Write(RefreshResult result, Settings settings)
    {
        try
        {
            AppPaths.EnsureDir();
            AppPaths.WriteAtomic(AppPaths.StatusFile, Build(result, settings).ToJson());
        }
        catch (Exception ex) { Log.Error("StatusSnapshot.Write", ex); }
    }
}

public sealed class StatusDevice
{
    [JsonPropertyName("key")] public string Key { get; init; } = "";
    [JsonPropertyName("name")] public string Name { get; init; } = "";
    [JsonPropertyName("kind")] public string Kind { get; init; } = "generic";
    [JsonPropertyName("origin")] public string Origin { get; init; } = "";
    [JsonPropertyName("valueKind")] public string ValueKind { get; init; } = "percent";
    [JsonPropertyName("percent")] public int? Percent { get; init; }
    [JsonPropertyName("bandCount")] public int BandCount { get; init; }
    [JsonPropertyName("bandLabel")] public string BandLabel { get; init; } = "";
    [JsonPropertyName("isLive")] public bool IsLive { get; init; }
    [JsonPropertyName("isStale")] public bool IsStale { get; init; }
    [JsonPropertyName("isLow")] public bool IsLow { get; init; }
    [JsonPropertyName("isFull")] public bool IsFull { get; init; }
    [JsonPropertyName("charging")] public bool Charging { get; init; }
    [JsonPropertyName("chargeText")] public string ChargeText { get; init; } = "";
    [JsonPropertyName("age")] public string Age { get; init; } = "";
    [JsonPropertyName("note")] public string Note { get; init; } = "";
}
