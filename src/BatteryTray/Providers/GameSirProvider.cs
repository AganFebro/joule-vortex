using BatteryTray.Core;
using BatteryTray.Interop;

namespace BatteryTray.Providers;

/// <summary>
/// Controle GameSir Nova 2 Lite (receptor 2.4 GHz 3537:1098 e cabo USB 3537:100F).
///
/// Protocolo na colecao vendor 0xFF7A / 0x0001 (65 bytes: report id 0x00 + 64 bytes),
/// baseado na documentacao aberta de AJAY0406/Gamesir-Nova-2-Lite-Battery-Detection:
///   Pergunta (uma por leitura, pela porta HidRequest): 00 01 01 00 ... (65 bytes).
///   Resposta: quadro 00 01 ... (avisos espontaneos F4 00 sao ignorados),
///   com o nivel de bateria em byte 19 (0..100 = percentual, 0xFF = carregando).
/// </summary>
public sealed class GameSirProvider : IBatteryProvider
{
    internal const ushort Vid = 0x3537;
    internal const ushort PidDongle = 0x1098;
    internal const ushort PidCable = 0x100F;
    private const ushort VendorUsagePage = 0xFF7A;
    private const ushort VendorUsage = 0x0001;
    private const int ReportLength = 65;

    private static readonly TimeSpan AskTimeout = TimeSpan.FromSeconds(1.2);

    public string Name => "GameSir";

    public IReadOnlyList<(ushort Vid, ushort Pid)> SupportedIds { get; } = new[]
    {
        (Vid, PidDongle),
        (Vid, PidCable),
    };

    internal static bool Owns(ushort vid, ushort pid) =>
        vid == Vid && (pid == PidDongle || pid == PidCable);

    public string LogicalKey(ushort vid, ushort pid) => "gamesir:nova2lite";

    public string DisplayName(ReadContext ctx) => "GameSir Nova 2 Lite";

    private static bool IsTarget(HidCollection c) =>
        Owns(c.Vid, c.Pid)
        && c.UsagePage == VendorUsagePage
        && c.Usage == VendorUsage
        && c.InputLen == ReportLength
        && c.OutputLen == ReportLength;

    public BatteryReading Read(ReadContext ctx)
    {
        bool wired = ctx.IsPresent(Vid, PidCable);
        if (!wired && !ctx.IsPresent(Vid, PidDongle))
            return BatteryReading.Disconnected(L.T("controle GameSir não está presente", "GameSir controller not present"));

        var target = ctx.Claimed.FirstOrDefault(IsTarget);
        if (target is null)
        {
            return wired
                ? BatteryReading.Charging(L.T("conectado pelo cabo; interface 0xFF7A ausente", "wired; 0xFF7A interface not present"))
                : BatteryReading.NoData(L.T("coleção 0xFF7A não encontrada", "0xFF7A collection not found"));
        }

        using var session = HidRequest.Open(new[] { target });
        if (session is null)
            return BatteryReading.NoData(L.T("não foi possível abrir a coleção 0xFF7A", "couldn’t open 0xFF7A collection"));

        var reply = session.Ask(target, BuildRequest(), IsBatteryReply, AskTimeout);
        if (reply is not null && ParseReply(reply, wired) is { } parsed)
            return parsed;

        if (wired && HidRequest.WaitingVid(target.HardwareId) is null)
            return BatteryReading.Charging(L.T("conectado pelo cabo", "wired"));

        return BatteryReading.NoData(L.T("sem resposta do controle (pode estar dormindo)", "no reply from controller (may be asleep)"));
    }

    internal static byte[] BuildRequest()
    {
        var req = new byte[ReportLength];
        req[0] = 0x00;
        req[1] = 0x01;
        req[2] = 0x01;
        return req;
    }

    internal static bool IsBatteryReply(byte[] r) =>
        r.Length >= 20 && r[0] == 0x00 && r[1] == 0x01;

    internal static BatteryReading? ParseReply(byte[] r, bool wired = false)
    {
        if (!IsBatteryReply(r)) return null;

        byte value = r[19];
        if (value == 0xFF)
            return BatteryReading.Charging(L.T("carregando", "charging"));

        if (value <= 100)
            return BatteryReading.Percentage(
                value,
                observedUtc: DateTime.UtcNow,
                chargeText: wired ? (value == 100 ? L.T("carga completa", "fully charged") : L.T("carregando", "charging")) : null);

        return null;
    }
}
