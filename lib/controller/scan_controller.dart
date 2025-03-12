import 'dart:collection';
import 'package:flutter/material.dart';
import 'package:camera/camera.dart';
import 'package:get/get.dart';
import 'package:tflite_flutter/tflite_flutter.dart';
import 'package:image/image.dart' as img;
import 'package:flutter/services.dart';
import 'dart:io';
import 'package:image_picker/image_picker.dart';

class SignDetectionController extends GetxController {
  late Interpreter interpreter;
  RxBool isProcessing = false.obs;
  RxString detectedText = "".obs;
  final int modelInputSize = 128;
  late GpuDelegateV2 gpuDelegate;
  final Queue<List<double>> frameQueue = Queue();
  final int maxQueueSize = 4;

  RxString imagePath = "".obs;
  RxBool isCameraMode = true.obs;
  RxBool isImageProcessing = false.obs;
  RxBool isPhotoMode = false.obs;
  final ImagePicker _picker = ImagePicker();

  @override
  void onInit() {
    super.onInit();
    SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
    initializeModel();
  }

  Future<void> initializeModel() async {
    try {
      final options = InterpreterOptions();

      // Tambahkan GPU Delegate
      try {
        options.addDelegate(GpuDelegateV2());
        print('GPU Delegate enabled');
      } catch (e) {
        print('Failed to add GPU Delegate: $e');
      }

      // Set thread count untuk CPU
      options.threads = 4;

      // Load model
      interpreter =
          await Interpreter.fromAsset('assets/model.tflite', options: options);
      //interpreter = await Interpreter.fromAsset('assets/model.tflite');
      print('Model loaded successfully');
    } catch (e) {
      print('Failed to load model: $e');
      interpreter = await Interpreter.fromAsset('assets/model.tflite');
    }
  }

  DateTime? _lastProcessingTime;
  static const int _processingInterval = 100;

  Future<void> processFrame(CameraImage frame) async {
    final now = DateTime.now();
    if (_lastProcessingTime != null &&
        now.difference(_lastProcessingTime!) <
            Duration(milliseconds: _processingInterval)) {
      return;
    }

    if (isProcessing.value) return;

    isProcessing.value = true;
    _lastProcessingTime = now;

    try {
      final processedImage = await preprocessFrame(frame);
      if (processedImage == null) return;

      // Process single frame
      final result = await runInference(processedImage);

      // Debug log
      print('Processing result: $result');

      if (result.isNotEmpty) {
        updateDetectionResult(result);
      }
    } catch (e) {
      print('Error processing frame: $e');
    } finally {
      isProcessing.value = false;
    }
  }

  // Tambahkan method untuk membersihkan queue
  void clearFrameQueue() {
    frameQueue.clear();
    isProcessing.value = false;
    print('Frame queue cleared');
  }

  Future<List<double>?> preprocessFrame(CameraImage frame) async {
    try {
      final rgbImage = await convertYUV420toRGB(frame);
      if (rgbImage == null) return null;

      final processedData = normalizeImage(rgbImage);
      return processedData;
    } catch (e) {
      print('Error in preprocessing: $e');
      return null;
    }
  }

  Future<img.Image?> convertYUV420toRGB(CameraImage image) async {
    try {
      final int width = image.width;
      final int height = image.height;

      final yBuffer = image.planes[0].bytes;
      final uBuffer = image.planes[1].bytes;
      final vBuffer = image.planes[2].bytes;

      final int yRowStride = image.planes[0].bytesPerRow;
      final int uvRowStride = image.planes[1].bytesPerRow;
      final int uvPixelStride = image.planes[1].bytesPerPixel!;

      final rgbImage = img.Image(width: width, height: height);

      for (int y = 0; y < height; y++) {
        for (int x = 0; x < width; x++) {
          final int uvIndex =
              uvPixelStride * (x / 2).floor() + uvRowStride * (y / 2).floor();
          final int index = y * width + x;

          final yValue = yBuffer[y * yRowStride + x];
          final uValue = uBuffer[uvIndex];
          final vValue = vBuffer[uvIndex];

          int r = (yValue + 1.402 * (vValue - 128)).toInt().clamp(0, 255);
          int g =
              (yValue - 0.344136 * (uValue - 128) - 0.714136 * (vValue - 128))
                  .toInt()
                  .clamp(0, 255);
          int b =
              (yValue + 1.772 * (uBuffer[uvIndex] - 128)).toInt().clamp(0, 255);

          rgbImage.setPixelRgb(x, y, r, g, b);
        }
      }

      return rgbImage;
    } catch (e) {
      print('Error converting image: $e');
      return null;
    }
  }

  List<double> normalizeImage(img.Image image) {
    print('\nNormalization process:');
    print('Input image size: ${image.width}x${image.height}');

    // 1. Center crop the image to make it square
    int size = image.width < image.height ? image.width : image.height;
    int xOffset = (image.width - size) ~/ 2;
    int yOffset = (image.height - size) ~/ 2;

    // Using named parameters for copyCrop
    var cropped =
        img.copyCrop(image, x: xOffset, y: yOffset, width: size, height: size);
    print('After cropping: ${cropped.width}x${cropped.height}');

    // 2. Resize to model input size
    final resized = img.copyResize(
      cropped,
      width: modelInputSize,
      height: modelInputSize,
    );
    print('After resizing: ${resized.width}x${resized.height}');

    // 3. Normalize pixel values and convert to RGB channels
    List<double> normalized = [];
    for (int y = 0; y < modelInputSize; y++) {
      for (int x = 0; x < modelInputSize; x++) {
        final pixel = resized.getPixel(x, y);
        // Normalize each channel separately
        normalized.add(pixel.r / 255.0); // Red channel
        normalized.add(pixel.g / 255.0); // Green channel
        normalized.add(pixel.b / 255.0); // Blue channel
      }
    }

    // Print statistics for debugging
    print('Normalized data length: ${normalized.length}');
    print(
        'Sample of normalized values: ${normalized.take(9).toList()}'); // Show first 3 pixels

    return normalized;
  }

  Future<String> runInference(List<double> inputData) async {
    try {
      print('Starting inference...');
      // Reshape input untuk single inference
      var input = inputData.reshape([1, modelInputSize, modelInputSize, 3]);
      print('Input reshaped successfully');

      // Prepare output tensor
      var output = List<List<double>>.filled(
        1,
        List<double>.filled(31, 0.0),
      );
      print('Output tensor prepared');

      // Run inference
      final stopwatch = Stopwatch()..start();
      interpreter.run(input, output);
      stopwatch.stop();

      print('Inference completed in ${stopwatch.elapsedMilliseconds}ms');
      print('Raw output: ${output[0]}');
      print('Output shape: ${output.length}x${output[0].length}');

      // Debug confidence scores
      var sortedIndices = List.generate(output[0].length, (i) => i)
        ..sort((a, b) => output[0][b].compareTo(output[0][a]));

      print('Top 3 predictions:');
      for (var i = 0; i < 3; i++) {
        var index = sortedIndices[i];
        print('  ${getSignText(index)}: ${output[0][index]}');
      }

      return interpretOutput(output[0]);
    } catch (e) {
      print('Error in inference: $e');
      return 'Error in inference: $e';
    }
  }

  String interpretOutput(List<dynamic> output) {
    try {
      double maxValue = double.negativeInfinity;
      int maxIndex = 0;
      final confidenceThreshold = 0.2; // Turunkan threshold untuk debugging

      final results = output is List ? output : [output];

      print('\nAll predictions (showing top 5):');
      var sortedIndices = List.generate(results.length, (i) => i)
        ..sort((a, b) => results[b].compareTo(results[a]));

      for (int i = 0; i < 5 && i < sortedIndices.length; i++) {
        int idx = sortedIndices[i];
        print(
            '${getSignText(idx)}: ${(results[idx] * 100).toStringAsFixed(2)}%');
      }

      for (int i = 0; i < results.length; i++) {
        double value =
            results[i] is double ? results[i] : results[i].toDouble();
        if (value > maxValue) {
          maxValue = value;
          maxIndex = i;
        }
      }

      print('\nBest prediction:');
      print('Class: ${getSignText(maxIndex)}');
      print('Confidence: ${(maxValue * 100).toStringAsFixed(2)}%');

      if (maxValue < confidenceThreshold) {
        return "Tidak terdeteksi (confidence: ${(maxValue * 100).toStringAsFixed(1)}%)";
      }

      return "${getSignText(maxIndex)} (${(maxValue * 100).toStringAsFixed(1)}%)";
    } catch (e) {
      print('Error in interpretOutput: $e');
      return "Error: $e";
    }
  }

  void updateDetectionResult(String result) {
    detectedText.value = result;
  }

  Future<void> processImage(File imageFile) async {
    if (isImageProcessing.value) return;

    isImageProcessing.value = true;
    try {
      print('Starting image processing...');
      final imageBytes = await imageFile.readAsBytes();
      print('Image bytes loaded: ${imageBytes.length}');

      final image = img.decodeImage(imageBytes);
      if (image == null) {
        print('Failed to decode image');
        return;
      }
      print('Original image size: ${image.width}x${image.height}');

      // Try different rotations and pick the one with highest confidence
      final rotations = [0, 90, 180, 270];
      double bestConfidence = 0.0;
      String bestResult = "Tidak terdeteksi";

      for (var angle in rotations) {
        print('\nTrying rotation angle: $angle');
        final rotatedImage = img.copyRotate(image, angle: angle);
        final processedData = normalizeImage(rotatedImage);

        // Run inference
        final result = await runInference(processedData);

        // Extract confidence from result
        final confidence = extractConfidence(result);
        print('Confidence for angle $angle: $confidence');

        if (confidence > bestConfidence) {
          bestConfidence = confidence;
          bestResult = result;
          print('New best result found at angle $angle');
        }
      }

      print('Final best confidence: $bestConfidence');
      print('Final best result: $bestResult');
      updateDetectionResult(bestResult);
    } catch (e) {
      print('Error processing image: $e');
      updateDetectionResult("Error: $e");
    } finally {
      isImageProcessing.value = false;
    }
  }

// Helper method to extract confidence from result string
  double extractConfidence(String result) {
    try {
      if (result.contains("confidence: ")) {
        final confidenceStr =
            result.split("confidence: ")[1].replaceAll("%)", "");
        return double.parse(confidenceStr) / 100;
      }
      return result == "Tidak terdeteksi" ? 0.0 : 1.0;
    } catch (e) {
      print('Error extracting confidence: $e');
      return 0.0;
    }
  }

  void enableCameraMode() {
    isCameraMode.value = true;
    isPhotoMode.value = false;
    detectedText.value = "";
    imagePath.value = "";
  }

  // Tambahkan method untuk reset mode
  void resetMode() {
    isPhotoMode.value = false;
    imagePath.value = "";
    detectedText.value = "";
  }

  Future<void> pickImageFromGallery() async {
    try {
      final XFile? pickedFile =
          await _picker.pickImage(source: ImageSource.gallery);
      if (pickedFile != null) {
        imagePath.value = pickedFile.path;
        await processImage(File(pickedFile.path));
      }
    } catch (e) {
      print('Error picking image: $e');
    }
  }

  // Fungsi untuk mengaktifkan mode gambar dari galeri
  void enableGalleryMode() {
    isCameraMode.value = false;
    detectedText.value = "";
  }

  Future<void> captureAndProcessImage() async {
    try {
      isImageProcessing.value = true;
      isPhotoMode.value = true;

      // Stop camera stream terlebih dahulu
      if (isCameraMode.value) {
        isCameraMode.value = false;
      }

      final XFile? photo = await _picker.pickImage(
        source: ImageSource.camera,
        preferredCameraDevice: CameraDevice.front,
      );

      if (photo != null) {
        print('\nProcessing captured photo:');
        print('Photo path: ${photo.path}');
        imagePath.value = photo.path;

        // Reset detected text sebelum memproses foto baru
        detectedText.value = "";

        // Ambil bytes dari foto
        final bytes = await File(photo.path).readAsBytes();
        print('Photo size: ${bytes.length} bytes');

        // Decode image
        final image = img.decodeImage(bytes);
        if (image == null) {
          print('Failed to decode image');
          updateDetectionResult("Error: Failed to decode image");
          return;
        }

        print('Original image size: ${image.width}x${image.height}');

        // Try different rotations and pick the one with highest confidence
        final rotations = [0, 90, 180, 270];
        double bestConfidence = 0.0;
        String bestResult = "Tidak terdeteksi";

        for (var angle in rotations) {
          print('\nTrying rotation angle: $angle');
          final rotatedImage = img.copyRotate(image, angle: angle);
          final processedData = normalizeImage(rotatedImage);

          // Run inference
          final result = await runInference(processedData);

          // Extract confidence from result
          final confidence = extractConfidence(result);
          print('Confidence for angle $angle: $confidence');

          if (confidence > bestConfidence) {
            bestConfidence = confidence;
            bestResult = result;
            print('New best result found at angle $angle');
          }
        }

        print('\nFinal results:');
        print('Best confidence: $bestConfidence');
        print('Best result: $bestResult');
        updateDetectionResult(bestResult);
      }
    } catch (e) {
      print('Error in captureAndProcessImage: $e');
      updateDetectionResult("Error: $e");
    } finally {
      isImageProcessing.value = false;
    }
  }

  String getSignText(int index) {
    Map<int, String> signMap = {
      0: "0",
      1: "1",
      2: "2",
      3: "5",
      4: "selamat",
      5: "pagi",
      6: "tidur",
      7: "terima",
      8: "kasih",
      9: "maaf",
      10: "tolong",
      11: "ya",
      12: "makan",
      13: "minum",
      14: "jalan",
      15: "rumah",
      16: "dingin",
      17: "jam",
      18: "teman",
      19: "ayah",
      20: "ibu",
      21: "baca",
      22: "sepatu",
      23: "handphone",
      24: "hujan",
      25: "foto",
      26: "sayur",
      27: "meja",
      28: "saya",
      29: "kamu",
      30: "pergi",
      // Tambahkan mapping lainnya
    };

    return signMap[index] ?? "Tidak terdeteksi";
  }

  @override
  void onClose() {
    SystemChrome.setPreferredOrientations([
      DeviceOrientation.portraitUp,
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]);
    clearFrameQueue();
    interpreter.close();
    super.onClose();
  }
}

class SignDetectorView extends StatelessWidget {
  final controller = Get.put(SignDetectionController());
  late CameraController cameraController;

  Future<void> setupCamera() async {
    final cameras = await availableCameras();
    cameraController = CameraController(
      cameras[1],
      ResolutionPreset.low,
      enableAudio: false,
      imageFormatGroup: ImageFormatGroup.bgra8888,
    );

    await cameraController.initialize();
    await cameraController.lockCaptureOrientation(DeviceOrientation.portraitUp);
    await cameraController.setFlashMode(FlashMode.off);
    //DateTime? lastProcessingTime;

    if (controller.isCameraMode.value) {
      await startCameraStream();
    }
  }

  Future<void> startCameraStream() async {
    DateTime? lastProcessingTime;
    await cameraController.startImageStream((image) {
      if (controller.isCameraMode.value && !controller.isPhotoMode.value) {
        final now = DateTime.now();
        if (lastProcessingTime == null ||
            now.difference(lastProcessingTime!).inMilliseconds > 500) {
          controller.processFrame(image);
          lastProcessingTime = now;
        }
      }
    });
  }

  Future<void> stopCameraStream() async {
    try {
      if (cameraController.value.isStreamingImages) {
        await cameraController.stopImageStream();
      }
    } catch (e) {
      print('Error stopping camera stream: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: FutureBuilder(
        future: setupCamera(),
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.done) {
            return Column(
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                  children: [
                    ElevatedButton(
                      onPressed: () async {
                        controller.enableCameraMode();
                        await startCameraStream(); // Restart camera stream
                      },
                      child: Text("Live Kamera"),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: controller.isCameraMode.value &&
                                !controller.isPhotoMode.value
                            ? Colors.blue
                            : Colors.grey,
                      ),
                    ),
                    ElevatedButton(
                      onPressed: () async {
                        await stopCameraStream(); // Stop camera stream
                        controller.captureAndProcessImage();
                      },
                      child: Text("Ambil Foto"),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: controller.isPhotoMode.value
                            ? Colors.blue
                            : Colors.grey,
                      ),
                    ),
                  ],
                ),
                Expanded(
                  child: Obx(() {
                    if (controller.isPhotoMode.value &&
                        controller.imagePath.value.isNotEmpty) {
                      return Column(
                        children: [
                          Expanded(
                            flex: 3,
                            child: Container(
                              margin: EdgeInsets.all(16),
                              decoration: BoxDecoration(
                                color: Colors.blue.shade50,
                                borderRadius: BorderRadius.circular(20),
                              ),
                              child: ClipRRect(
                                borderRadius: BorderRadius.circular(20),
                                child: Image.file(
                                  File(controller.imagePath.value),
                                  fit: BoxFit.contain,
                                ),
                              ),
                            ),
                          ),
                          Expanded(
                            flex: 1,
                            child: Container(
                              padding: EdgeInsets.all(16),
                              child: Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  if (controller.isImageProcessing.value)
                                    CircularProgressIndicator()
                                  else
                                    Text(
                                      controller.detectedText.value.isEmpty
                                          ? "Tidak terdeteksi"
                                          : controller.detectedText.value,
                                      style: TextStyle(
                                        fontSize: 24,
                                        fontWeight: FontWeight.bold,
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ),
                        ],
                      );
                    } else if (controller.isCameraMode.value) {
                      return Column(
                        children: [
                          Expanded(
                            flex: 3,
                            child: Container(
                              margin: EdgeInsets.all(16),
                              decoration: BoxDecoration(
                                color: Colors.blue.shade50,
                                borderRadius: BorderRadius.circular(20),
                              ),
                              child: AspectRatio(
                                aspectRatio: 16 / 9,
                                child: Transform.rotate(
                                  angle: -90 * 3.14159 / 180,
                                  child: CameraPreview(cameraController),
                                ),
                              ),
                            ),
                          ),
                          Expanded(
                            flex: 1,
                            child: Container(
                              padding: EdgeInsets.all(16),
                              child: Text(
                                controller.detectedText.value.isEmpty
                                    ? "Mendeteksi..."
                                    : controller.detectedText.value,
                                style: TextStyle(
                                  fontSize: 24,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ),
                          ),
                        ],
                      );
                    }
                    return Container();
                  }),
                ),
              ],
            );
          }
          return Center(child: CircularProgressIndicator());
        },
      ),
    );
  }
}
