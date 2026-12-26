using BatteryTray.Core;
using BatteryTray.Interop;

namespace BatteryTray.Providers;

/// <summary>
/// Receptor 3554:FA09 (AULA, iLovbee e outros), ou AULA F75 no cabo.
/// No dongle, escuta as notificações de bateria e ainda pode pedir uma leitura
/// sob demanda pela porta HidRequest, com a autorização normal.
/// https://github.com/ushineko/sanshoku/tree/main/aula
/// </summary>
public sealed class AulaF75Provider : IBatteryProvider, IPassiveListenerProvider
{
    internal const ushort WirelessVid = 0x3554, WirelessPid = 0xFA09;
    internal const ushort WiredVid = 0x258A, WiredPid = 0x010C;
    private const byte ReportId = 0x13, BatteryCommand = 0x4A;
    private const int ReportLength = 20;
    private static readonly TimeSpan AskTimeout = TimeSpan.FromMilliseconds(800);

    private readonly PassiveReportListener _listener = new("Compx keyboard", IsBatteryCollection, ParseAndLogUnknown);

    public string Name => "Compx keyboard";
    public IReadOnlyList<(ushort Vid, ushort Pid)> SupportedIds { get; } = new[]
    {
        (WirelessVid, WirelessPid), (WiredVid, WiredPid),
    };

    public string LogicalKey(ushort vid, ushort pid) => "aula:f75";

    public string DisplayName(ReadContext ctx) => ctx.IsPresent(WiredVid, WiredPid)
        ? "AULA F75" : Known.Name(WirelessVid, WirelessPid)!;

    public void EnsureListening(IReadOnlyList<HidCollection> collections) => _listener.Ensure(collections);
    public void StopListening() => _listener.Stop();
    public bool IsListening => _listener.IsListening;

    public event Action? ValueChanged
    {
        add => _listener.ValueChanged += value;
        remove => _listener.ValueChanged -= value;
    }

    public BatteryReading Read(ReadContext ctx)
    {
        bool wired = ctx.IsPresent(WiredVid, WiredPid);
        if (!ctx.IsPresent(WirelessVid, WirelessPid))
        {
            if (!wired) return BatteryReading.Disconnected();
            return BatteryReading.Charging(L.T(
                "conectado pelo cabo; esta interface não informa um percentual confiável",
                "wired; this interface does not report a trustworthy percentage"));
        }

        var reading = ReadWireless(ctx.Claimed, ctx.Settings.PassiveListenersEnabled);
        if (wired && reading.Status == ReadingStatus.NoData &&
            HidRequest.WaitingVid($"{WirelessVid:X4}:{WirelessPid:X4}") is null)
        {
            return BatteryReading.Charging(L.T(
                "conectado pelo cabo; o receptor não informou um percentual confiável",
                "wired; the receiver did not report a trustworthy percentage"));
        }

        return reading;
    }

    internal static bool IsWirelessReceiver(ushort vid, ushort pid) => (vid, pid) == (WirelessVid, WirelessPid);

    private static bool IsBatteryCollection(HidCollection c) => IsWirelessReceiver(c.Vid, c.Pid) &&
        c.UsagePage == 0xFF02 && c.Usage == 0x0002 && c.InputLen == ReportLength && c.OutputLen == ReportLength;

    private BatteryReading ReadWireless(IReadOnlyList<HidCollection> collections, bool passive)
    {
        var target = collections.FirstOrDefault(IsBatteryCollection);
        if (target is null)
            return BatteryReading.NoData(L.T(
                "não achei o canal de bateria 0xFF02 desta revisão",
                "couldn’t find this revision’s 0xFF02 battery channel"));

        if (passive && !HidRequest.Live) _listener.Ensure(collections);
        var last = passive ? _listener.LastFor(target.Path) : null;
        if (last is { } sample && (HidRequest.Live || DateTime.UtcNow - sample.SeenUtc < TimeSpan.FromSeconds(10)))
            return BatteryReading.Percentage(sample.Percent, observedUtc: sample.SeenUtc);

        if (!HidRequest.Live)
        {
            using var session = HidRequest.Open(target, passive ? _listener.ReaderFor(target.Path) : null);
            var reply = session?.Ask(target, BuildRequest(), IsBatteryReply, AskTimeout);
            if (reply is not null) return Decode(reply);
            last = passive ? _listener.LastFor(target.Path) : null;
            if (last is { } received) return BatteryReading.Percentage(received.Percent, observedUtc: received.SeenUtc);
        }

        return BatteryReading.NoData(L.T(
            "aguardando o teclado avisar o nível de bateria (alguns, como o iLovbee B87, não respondem à pergunta e só avisam por conta própria)",
            "waiting for the keyboard to report a battery level (some, like the iLovbee B87, ignore the request and only report on their own)"));
    }

    // O driver do iLovbee (DeviceDriver.exe, tratador do comando 0x0A) le so
    // [5]=tipo, [6]=nivel e [7]=estado; tipo 5 e' bateria. Ele nao confere [2]
    // nem [4], entao aqui tambem nao. Estado 0x01 = na bateria; outros estados
    // (0x10 = cabo) nao viram percentual. O mesmo formato aparece no dongle
    // F87 Pro: https://github.com/akapzg/2.4Gbattery
    // O B87 nao responde a pergunta 0x4A: a bateria so chega por esse aviso.
    internal static int? ParseStatusPercent(byte[] report) =>
        report.Length == ReportLength && report[0] == ReportId && report[1] == 0x0A &&
        report[5] == 0x05 && report[6] <= 100 && report[7] == 0x01 &&
        report[^1] == Checksum(report) ? report[6] : null;

    private static readonly HashSet<string> LoggedUnknown = new();

    // Aviso 0x0A que o parser recusou fica no log (uma vez por conteudo),
    // para o proximo formato de teclado poder ser estudado sem adivinhar.
    private static int? ParseAndLogUnknown(byte[] report)
    {
        int? percent = ParseStatusPercent(report);
        if (percent is null && report.Length == ReportLength && report[0] == ReportId && report[1] == 0x0A)
        {
            string hex = BitConverter.ToString(report);
            bool first;
            lock (LoggedUnknown) first = LoggedUnknown.Count < 32 && LoggedUnknown.Add(hex);
            if (first) Log.Write($"Compx keyboard: aviso 0x0A sem bateria reconhecida ({hex})");
        }
        return percent;
    }

    internal static byte[] BuildRequest()
    {
        var report = new byte[ReportLength];
        report[0] = ReportId;
        report[1] = BatteryCommand;
        report[^1] = Checksum(report);
        return report;
    }

    internal static byte Checksum(ReadOnlySpan<byte> report)
    {
        if (report.Length < ReportLength) return 0;
        byte sum = 0;
        for (int i = 0; i < ReportLength - 1; i++) sum += report[i];
        return sum;
    }

    internal static bool IsBatteryReply(byte[] report) =>
        report.Length >= ReportLength &&
        report[0] == ReportId &&
        (report[1] & 0x7F) == BatteryCommand &&
        report[ReportLength - 1] == Checksum(report);

    internal static BatteryReading Decode(byte[] report)
    {
        if (!IsBatteryReply(report))
            return BatteryReading.NoData(L.T("resposta AULA inválida", "invalid AULA reply"));

        return report[6] switch
        {
            0x10 => BatteryReading.Charging(L.T(
                "cabo conectado; o aparelho informa 100% não confiáveis enquanto está no cabo",
                "cable connected; the device reports an unreliable 100% while wired")),
            0x01 when report[5] is >= 1 and <= 100 => BatteryReading.Percentage(report[5]),
            0x01 => BatteryReading.NoData(L.T("nível de bateria fora da faixa", "battery level is out of range")),
            _ => BatteryReading.NoData(L.T("estado de energia desconhecido", "unknown power state")),
        };
    }
}
