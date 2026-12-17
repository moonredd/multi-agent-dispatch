using System;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Net;
using System.Net.Http;
using System.Net.Http.Headers;
using System.Security.Cryptography;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using System.Web.Script.Serialization;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Markup;
using System.Windows.Media;
using System.Windows.Media.Animation;
using System.Windows.Threading;

public sealed class BalanceCard : Window
{
    const string KeyFile = @"F:\Codex\Projects\OpenCode-DeepSeek\secrets\deepseek-key.dpapi";
    const string Endpoint = "https://api.deepseek.com/user/balance";
    static readonly CultureInfo Invariant = CultureInfo.InvariantCulture;
    readonly HttpClient http = new HttpClient(new HttpClientHandler { AllowAutoRedirect = false })
        { Timeout = TimeSpan.FromSeconds(15) };
    readonly DispatcherTimer timer = new DispatcherTimer { Interval = TimeSpan.FromMinutes(1) };
    readonly StackPanel amounts;
    readonly TextBlock label;
    readonly Storyboard motion = new Storyboard();
    bool busy, closed, docked = true;
    DateTime lastSuccess;

    // All artwork is drawn at device-independent resolution with the card.
    const string Artwork = @"
<Grid xmlns='http://schemas.microsoft.com/winfx/2006/xaml/presentation'
      Width='238' Height='98' Margin='10' Background='Transparent'>
  <Border CornerRadius='21' Margin='2,3,2,0' Background='#77061231'>
    <Border.Effect><DropShadowEffect Color='#060D27' Opacity='.44' BlurRadius='13' ShadowDepth='2'/></Border.Effect>
  </Border>
  <Grid>
    <Grid.Clip><RectangleGeometry Rect='0,0,238,98' RadiusX='21' RadiusY='21'/></Grid.Clip>
    <Grid.Background>
      <LinearGradientBrush StartPoint='.15,0' EndPoint='1,.85'>
        <GradientStop Color='#07152F' Offset='0'/><GradientStop Color='#152C67' Offset='.55'/>
        <GradientStop Color='#2054B4' Offset='1'/>
      </LinearGradientBrush>
    </Grid.Background>
    <Canvas IsHitTestVisible='False'>
      <Ellipse Name='SkyGlow' Width='212' Height='160' Canvas.Left='89' Canvas.Top='-23'>
        <Ellipse.Fill>
          <RadialGradientBrush>
            <GradientStop Color='#C431B5FF' Offset='0'/><GradientStop Color='#804271FC' Offset='.55'/>
            <GradientStop Color='#003245DF' Offset='1'/>
          </RadialGradientBrush>
        </Ellipse.Fill>
      </Ellipse>
      <Path Name='Aurora' Data='M38 -30 H273 V48 C229 -4 145 41 69 48 Q141 27 140 -30Z'>
        <Path.Fill><LinearGradientBrush StartPoint='.47,.08' EndPoint='.55,.86'>
          <GradientStop Color='#004538F2' Offset='0'/><GradientStop Color='#705C62F4' Offset='.55'/>
          <GradientStop Color='#495EE9FF' Offset='.83'/><GradientStop Color='#001781FF' Offset='1'/>
        </LinearGradientBrush></Path.Fill>
      </Path>
      <Ellipse Canvas.Left='183' Canvas.Top='-13' Width='56' Height='56'>
        <Ellipse.Fill><RadialGradientBrush>
          <GradientStop Color='#9060D8FF' Offset='0'/><GradientStop Color='#0056B6FF' Offset='1'/>
        </RadialGradientBrush></Ellipse.Fill>
      </Ellipse>
      <Path Fill='#FFF8DA' Data='M212 8 A7 7 0 1 0 218 18 A7.3 7.3 0 0 1 212 8Z'/>
      <Path Name='Spark' Data='M128 34 Q133 34 134 28 Q135 34 140 34 Q135 35 134 41 Q133 35 128 34' Fill='#E1FFFF'/>
      <Path Name='Starlight' Data='M181 20 Q184 20 185 16 Q186 20 189 20 Q186 21 185 25 Q184 21 181 20
                  M113 10 Q116 10 116 6 Q117 10 120 10 Q117 11 116 14 Q116 11 113 10' Fill='#A5EEFF'/>
      <Path Fill='#ACD6FF' Data='M97 32 h1.3 v1.3 h-1.3Z M145 12 h2 v2 h-2Z M196 7 h1.2 v1.2 h-1.2Z
                 M155 19 h1 v1 h-1Z M226 22 h1.5 v1.5 h-1.5Z M122 22 h1 v1 h-1Z M193 31 h1.6 v1.6 h-1.6Z'/>
      <!-- A full wavelength of travel makes each loop seamless. -->
      <Canvas Name='FarTide'>
        <Path Data='M-160 73 q40 -15 80 0 t80 0 t80 0 t80 0 t80 0 t80 0 t80 0 t80 0 V110 H-160Z'>
          <Path.Fill><LinearGradientBrush StartPoint='0,0' EndPoint='0,1'>
            <GradientStop Color='#9272DFFF' Offset='0'/><GradientStop Color='#292259EE' Offset='.65'/>
          </LinearGradientBrush></Path.Fill>
        </Path>
        <Path Data='M-160 73 q40 -15 80 0 t80 0 t80 0 t80 0 t80 0 t80 0 t80 0 t80 0'
              Stroke='#7877EFFF' StrokeThickness='.8'/>
      </Canvas>
      <Canvas Name='MidTide'>
        <Path Data='M-128 80 q32 11 64 0 t64 0 t64 0 t64 0 t64 0 t64 0 t64 0 t64 0 V110 H-128Z'>
          <Path.Fill><LinearGradientBrush StartPoint='0,0' EndPoint='0,1'>
            <GradientStop Color='#CA3297FD' Offset='0'/><GradientStop Color='#DE123FA9' Offset='.62'/>
          </LinearGradientBrush></Path.Fill>
        </Path>
        <Path Data='M-128 80 q32 11 64 0 t64 0 t64 0 t64 0 t64 0 t64 0 t64 0 t64 0'
              Stroke='#8A74DFFF' StrokeThickness='1.1'/>
      </Canvas>
      <Canvas Name='NearTide'>
        <Path Data='M-192 90 q48 -14 96 0 t96 0 t96 0 t96 0 t96 0 t96 0 t96 0 V116 H-192Z' Fill='#E00A2364'/>
        <Path Data='M-192 90 q48 -14 96 0 t96 0 t96 0 t96 0 t96 0 t96 0 t96 0'
              Stroke='#8A66A8FF' StrokeThickness='.9'/>
      </Canvas>
      <Path Name='Glints' Data='M145 77 q7 -1 14 0 M164 80 q10 -1 20 0 M202 74 q6 -1 12 0
                   M190 83 h6 M211 87 h10 M175 86 h4' Stroke='#A7E6FFFF' StrokeThickness='1.2' StrokeStartLineCap='Round' StrokeEndLineCap='Round'/>
      <!-- Shade the water under the amount to maintain contrast at every phase. -->
      <Rectangle Width='165' Height='98'>
        <Rectangle.Fill><LinearGradientBrush StartPoint='0,0' EndPoint='1,0'>
          <GradientStop Color='#F0091833' Offset='0'/><GradientStop Color='#D20D2046' Offset='.52'/>
          <GradientStop Color='#00102958' Offset='1'/>
        </LinearGradientBrush></Rectangle.Fill>
      </Rectangle>
      <Ellipse Name='BubbleLeft' Canvas.Left='135' Canvas.Top='80' Width='4.6' Height='4.6' Stroke='#A3F8FF' Fill='#3334C5FF' StrokeThickness='.8'/>
      <Ellipse Name='BubbleRight' Canvas.Left='220' Canvas.Top='81' Width='5.4' Height='5.4' Stroke='#ACEFFF' Fill='#3534C5FF' StrokeThickness='.9'/>
      <Ellipse Name='Foam' Canvas.Left='214' Canvas.Top='78' Width='2.7' Height='2.7' Fill='#C1F8FF'/>
      <!-- A little whale breaking the surface -->
      <Canvas Name='Whale'>
      <Path Name='Spray' Data='M165 31 C164 27 158 23 156 26 C154 29 160 28 165 31Z
                  M166 29 C165 24 166 17 169 18 C173 20 168 23 166 29Z
                  M169 30 C172 26 177 25 177 28 C176 30 173 28 169 30Z' Fill='#8AEAFF'/>
      <Path Data='M145 56 C145 38 166 27 183 37 C193 42 198 50 207 43
                  C201 41 198 35 200 27 Q210 28 213 36 Q217 28 228 30
                  Q226 41 216 43 C208 66 186 77 163 71 C153 69 145 64 145 56Z'>
        <Path.Fill><LinearGradientBrush StartPoint='.3,0' EndPoint='.5,1'>
          <GradientStop Offset='0' Color='#9DF7FF'/><GradientStop Offset='.33' Color='#44C6FF'/>
          <GradientStop Offset='.70' Color='#3280FF'/><GradientStop Offset='1' Color='#164BDF'/>
        </LinearGradientBrush></Path.Fill>
      </Path>
      <Path Data='M145 56 C151 64 168 60 178 63 Q192 67 207 55 C197 69 177 76 161 71 Q145 66 145 56Z'>
        <Path.Fill><LinearGradientBrush StartPoint='0,.3' EndPoint='.9,.65'>
          <GradientStop Color='#F2FFFF' Offset='0'/><GradientStop Color='#B1E6FF' Offset='.49'/>
          <GradientStop Color='#68A1FF' Offset='1'/>
        </LinearGradientBrush></Path.Fill>
      </Path>
      <Path Data='M148 60 Q155 64 162 60' Stroke='#14376E' StrokeThickness='1.45' StrokeStartLineCap='Round' StrokeEndLineCap='Round'/>
      <Path Data='M174 56 Q178 69 192 64 Q187 55 179 54Z' Fill='#245BDD'/>
      <Path Data='M173 55 Q179 66 192 63 Q186 54 177 53Z' Fill='#4EA6FF'/>
      <Path Data='M176 58 Q183 64 191 63' Stroke='#7DD7FF' StrokeThickness='1.1'/>
      <Path Data='M152 44 Q159 36 171 36' Stroke='#B3F5FF' StrokeThickness='2.2' StrokeStartLineCap='Round' StrokeEndLineCap='Round'/>
      <Ellipse Canvas.Left='157' Canvas.Top='49' Width='6' Height='7' Fill='#071B4D'/>
      <Ellipse Canvas.Left='158' Canvas.Top='49.8' Width='2.4' Height='2.4' Fill='White'/>
      <Ellipse Canvas.Left='164' Canvas.Top='55.5' Width='6' Height='2.9' Fill='#D3F9ADCA'/>
      </Canvas>
    </Canvas>
    <StackPanel VerticalAlignment='Center' HorizontalAlignment='Left' Margin='18,-3,0,0'>
      <TextBlock Name='Brand' FontFamily='Segoe UI' FontWeight='SemiBold' FontSize='14'
                 Foreground='#B9D9FF' Margin='1,0,0,1' Text='DeepSeek'/>
      <Viewbox Stretch='Uniform' StretchDirection='DownOnly' MaxWidth='117' MaxHeight='49' HorizontalAlignment='Left'>
        <StackPanel Name='Amounts'/>
      </Viewbox>
    </StackPanel>
  </Grid>
  <Border BorderThickness='1' CornerRadius='21' IsHitTestVisible='False'>
    <Border.BorderBrush><LinearGradientBrush StartPoint='0,0' EndPoint='.35,1'>
      <GradientStop Color='#8187BFFF' Offset='0'/><GradientStop Color='#31488DEF' Offset='.65'/>
      <GradientStop Color='#726DD8FF' Offset='1'/>
    </LinearGradientBrush></Border.BorderBrush>
  </Border>
</Grid>";

    void Animate(UIElement element, DependencyProperty property,
                 double from, double to, double seconds, bool oscillate = true, double delay = 0)
    {
        var animation = new DoubleAnimation(from, to, TimeSpan.FromSeconds(seconds)) {
            AutoReverse = oscillate, RepeatBehavior = RepeatBehavior.Forever,
            BeginTime = TimeSpan.FromSeconds(delay)
        };
        if (oscillate) animation.EasingFunction = new SineEase { EasingMode = EasingMode.EaseInOut };
        Storyboard.SetTarget(animation, element);
        var target = new PropertyPath(property);
        if (property == TranslateTransform.XProperty || property == TranslateTransform.YProperty)
        {
            if (!(element.RenderTransform is TranslateTransform)) element.RenderTransform = new TranslateTransform();
            target = new PropertyPath("(0).(1)", RenderTransformProperty, property);
        }
        Storyboard.SetTargetProperty(animation, target);
        motion.Children.Add(animation);
    }

    void Bubble(Grid card, string name, double height, double period, double delay)
    {
        var bubble = (UIElement)card.FindName(name);
        bubble.Opacity = 0;
        Animate(bubble, TranslateTransform.XProperty, -2, 3, period * .32);
        Animate(bubble, TranslateTransform.YProperty, 0, -height, period, false, delay);
        var fade = new DoubleAnimationUsingKeyFrames {
            Duration = TimeSpan.FromSeconds(period), RepeatBehavior = RepeatBehavior.Forever,
            BeginTime = TimeSpan.FromSeconds(delay)
        };
        fade.KeyFrames.Add(new LinearDoubleKeyFrame(0, KeyTime.FromPercent(0)));
        fade.KeyFrames.Add(new LinearDoubleKeyFrame(.95, KeyTime.FromPercent(.16)));
        fade.KeyFrames.Add(new LinearDoubleKeyFrame(.75, KeyTime.FromPercent(.54)));
        fade.KeyFrames.Add(new LinearDoubleKeyFrame(0, KeyTime.FromPercent(.88)));
        Storyboard.SetTarget(fade, bubble);
        Storyboard.SetTargetProperty(fade, new PropertyPath(OpacityProperty));
        motion.Children.Add(fade);
    }

    void BuildMotion(Grid card)
    {
        Timeline.SetDesiredFrameRate(motion, 24);
        Animate((UIElement)card.FindName("FarTide"), TranslateTransform.XProperty, 0, -160, 16, false);
        Animate((UIElement)card.FindName("MidTide"), TranslateTransform.XProperty, -128, 0, 10, false);
        Animate((UIElement)card.FindName("NearTide"), TranslateTransform.XProperty, 0, -192, 12, false);
        Animate((UIElement)card.FindName("SkyGlow"), TranslateTransform.XProperty, -21, 16, 6.5);
        Animate((UIElement)card.FindName("Aurora"), TranslateTransform.YProperty, -10, 8, 5.4);
        Animate((UIElement)card.FindName("Glints"), TranslateTransform.XProperty, -6, 6, 2.6);
        Animate((UIElement)card.FindName("Glints"), OpacityProperty, .23, .94, 1.9);
        Animate((UIElement)card.FindName("Spark"), OpacityProperty, .36, 1, 1.6);
        Animate((UIElement)card.FindName("Starlight"), OpacityProperty, 1, .24, 2.4);
        Animate((UIElement)card.FindName("Whale"), TranslateTransform.YProperty, -2.6, 2.6, 2.2);
        Animate((UIElement)card.FindName("Spray"), TranslateTransform.YProperty, -1.6, .7, 1.1);
        Bubble(card, "BubbleLeft", 35, 5.4, 0);
        Bubble(card, "BubbleRight", 31, 4.6, .6);
        Bubble(card, "Foam", 28, 4.6, 1.3);
    }

    public BalanceCard()
    {
        Title = "DeepSeek 余额";
        WindowStyle = WindowStyle.None;
        ResizeMode = ResizeMode.NoResize;
        AllowsTransparency = true;
        Background = null;
        Topmost = true;
        ShowActivated = false;
        ShowInTaskbar = false;
        Width = 258;
        Height = 118;
        var card = (Grid)XamlReader.Parse(Artwork);
        Content = card;
        BuildMotion(card);
        label = (TextBlock)card.FindName("Brand");
        amounts = (StackPanel)card.FindName("Amounts");
        SetAmounts(new string[] { "—" });
        Place();
        var menu = new ContextMenu();
        var refresh = new MenuItem { Header = "刷新余额" };
        refresh.Click += async delegate { await Refresh(); };
        var animate = new MenuItem { Header = "动态背景", IsCheckable = true, IsChecked = true };
        animate.Click += delegate {
            if (animate.IsChecked) motion.Resume(card);
            else motion.Pause(card);
        };
        var exit = new MenuItem { Header = "退出" };
        exit.Click += delegate { Close(); };
        menu.Items.Add(refresh);
        menu.Items.Add(animate);
        menu.Items.Add(exit);
        card.ContextMenu = menu;
        card.MouseLeftButtonDown += delegate {
            DragMove();
            docked = false;
            Place();
        };
        timer.Tick += async delegate { await Refresh(); };
        Loaded += async delegate {
            SystemParameters.StaticPropertyChanged += WorkAreaChanged;
            motion.Begin(card, true);
            timer.Start();
            await Refresh();
        };
        Closed += delegate {
            closed = true;
            SystemParameters.StaticPropertyChanged -= WorkAreaChanged;
            motion.Remove(card);
            timer.Stop();
            http.Dispose();
        };
    }

    void WorkAreaChanged(object sender, System.ComponentModel.PropertyChangedEventArgs e)
    {
        if (e.PropertyName == "WorkArea") Dispatcher.BeginInvoke(new Action(Place));
    }

    void Place()
    {
        var area = SystemParameters.WorkArea;
        Left = docked ? area.Right - Width - 8 : Math.Max(area.Left, Math.Min(Left, area.Right - Width));
        Top = docked ? area.Bottom - Height - 8 : Math.Max(area.Top, Math.Min(Top, area.Bottom - Height));
    }

    void SetAmounts(string[] values)
    {
        amounts.Children.Clear();
        foreach (string value in values)
        {
            var text = new TextBlock {
                FontFamily = new FontFamily("Segoe UI"), FontWeight = FontWeights.SemiBold,
                Foreground = Brushes.White, FontSize = 36, LineHeight = 45
            };
            if (value.Length > 1)
            {
                text.Inlines.Add(new System.Windows.Documents.Run(value.Substring(0,1) + " ") {
                    FontSize = 23, Foreground = new SolidColorBrush(Color.FromRgb(168,220,255))
                });
            }
            text.Inlines.Add(value.Length > 1 ? value.Substring(1) : value);
            amounts.Children.Add(text);
        }
    }

    static string ReadKey()
    {
        // Windows PowerShell's ConvertFrom-SecureString uses current-user DPAPI.
        string hex = File.ReadAllText(KeyFile).Trim();
        byte[] encrypted = new byte[hex.Length / 2];
        for (int i = 0; i < encrypted.Length; i++)
            encrypted[i] = byte.Parse(hex.Substring(i * 2, 2), NumberStyles.HexNumber, Invariant);
        byte[] plain = ProtectedData.Unprotect(encrypted, null, DataProtectionScope.CurrentUser);
        try { return Encoding.Unicode.GetString(plain).Trim(); }
        finally { Array.Clear(plain, 0, plain.Length); }
    }

    public class Account { public Row[] balance_infos { get; set; } }
    public class Row
    {
        public string currency { get; set; }
        public string total_balance { get; set; }
    }

    public static string[] Parse(string json)
    {
        var account = new JavaScriptSerializer().Deserialize<Account>(json);
        if (account == null || account.balance_infos == null || account.balance_infos.Length == 0)
            throw new FormatException();
        return account.balance_infos.Select(row => {
            if (row.currency != "CNY" && row.currency != "USD") throw new FormatException();
            decimal total = decimal.Parse(row.total_balance,
                NumberStyles.AllowLeadingSign | NumberStyles.AllowDecimalPoint, Invariant);
            return (row.currency == "CNY" ? "¥" : "$") + total.ToString("0.00##", Invariant);
        }).ToArray();
    }

    async Task Refresh()
    {
        if (busy || closed) return;
        busy = true;
        try
        {
            using (var request = new HttpRequestMessage(HttpMethod.Get, Endpoint))
            {
                request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", ReadKey());
                using (var response = await http.SendAsync(request))
                {
                    response.EnsureSuccessStatusCode();
                    var values = Parse(await response.Content.ReadAsStringAsync());
                    if (closed) return;
                    SetAmounts(values);
                    lastSuccess = DateTime.Now;
                    label.Text = "DeepSeek";
                    amounts.Opacity = 1;
                    Title = "DeepSeek 余额 · " + lastSuccess.ToString("HH:mm:ss");
                }
            }
        }
        catch (Exception)
        {
            if (closed) return;
            label.Text = lastSuccess == default(DateTime) ? "查询失败" : "上次 " + lastSuccess.ToString("HH:mm");
            amounts.Opacity = .7;
            Title = "DeepSeek 余额 · " + label.Text;
        }
        finally { busy = false; }
    }

    [STAThread]
    public static void Main()
    {
        bool first;
        using (var mutex = new Mutex(true, @"Local\DeepSeekBlueWhaleBalance", out first))
        {
            if (!first) return;
            ServicePointManager.SecurityProtocol = SecurityProtocolType.Tls12;
            new Application().Run(new BalanceCard());
        }
    }
}
