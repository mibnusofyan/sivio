import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:sivio_mobile/pages/homePage.dart';

void main() async {
  runApp(const MyApp());
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
        title: 'SIVIO',
        theme: ThemeData(
          colorScheme: ColorScheme.fromSeed(
            seedColor: Colors.blue,
            primary: Colors.blue,
            secondary: Colors.blue.shade800,
            inversePrimary: Colors.blue.shade100,
          ),
          useMaterial3: true,
          appBarTheme: AppBarTheme(
            backgroundColor: Colors.blue,
            foregroundColor: Colors.white,
          ),
        ),
        home: GetMaterialApp(
          debugShowCheckedModeBanner: false,
          home: Homepage(),
        ));
  }
}
