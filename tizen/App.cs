using Tizen.Flutter.Embedding;

namespace Runner
{
    public class App : FlutterApplication
    {
        protected override void OnCreate()
        {
            base.OnCreate();

            GeneratedPluginRegistrant.RegisterPlugins(this);
        }

        // Fork: the remote's Exit button ends the app through the system, and the
        // engine's teardown that follows took about 15 s. Nothing the app needs
        // runs in it (the log is written as it goes), so end the process if it
        // is still there after 1.5 s.
        protected override void OnTerminate()
        {
            new System.Threading.Thread(() =>
            {
                System.Threading.Thread.Sleep(1500);
                System.Diagnostics.Process.GetCurrentProcess().Kill();
            })
            { IsBackground = true }.Start();
            base.OnTerminate();
        }

        static void Main(string[] args)
        {
            var app = new App();
            app.Run(args);
        }
    }
}
