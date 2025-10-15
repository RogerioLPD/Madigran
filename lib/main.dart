import 'package:flutter/material.dart';
import 'package:madigran1/screens/home_page.dart';
import 'package:madigran1/screens/splash_screen.dart';
import 'package:madigran1/services/provider.dart';
import 'package:madigran1/theme.dart';
import 'package:provider/provider.dart';

void main() {
  runApp(
    MultiProvider(
      providers: [
        // Provider global do ProjectMetrics
        ChangeNotifierProvider<ProjectMetricsProvider>(
          create: (_) =>
              ProjectMetricsProvider(null), // inicia com null, você vai setar o projeto depois
        ),
      ],
      child: const MyApp(),
    ),
  );
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Madigran',
      debugShowCheckedModeBanner: false,
      theme: lightTheme,
      darkTheme: darkTheme,
      themeMode: ThemeMode.light,
      home: const SplashScreen(),
    );
  }
}
