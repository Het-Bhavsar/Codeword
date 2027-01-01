import 'dart:convert';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mesh_ble/mesh_ble.dart';

import 'look.dart';
import 'motion.dart';
import 'start.dart';
import 'store.dart';

/// This person's own picture and bio, both optional.
class ProfileEditor extends StatefulWidget {
  const ProfileEditor(this.store, {super.key, required this.onDone, this.title});
  final ChatStore store;
  final VoidCallback onDone;
  final String? title;

  @override
  State<ProfileEditor> createState() => _ProfileEditorState();
}

class _ProfileEditorState extends State<ProfileEditor> {
  late final _bio = TextEditingController(text: widget.store.me.bio);
  late Uint8List? _picture = widget.store.me.picture;
  late ui.Image? _face = widget.store.myFace;
  bool _busy = false;

  @override
  void dispose() {
    _bio.dispose();
    super.dispose();
  }

  Future<void> _pick(ImageSource from) async {
    final s = widget.store;
    XFile? x;
    // The picker is another app, and that must not lock this one.
    s.isPicking = true;
    try {
      x = await ImagePicker().pickImage(source: from, maxWidth: 1200, maxHeight: 1200, requestFullMetadata: false);
    } on PlatformException {
      if (mounted) toast(context, 'No access. Allow it in your phone’s settings.');
    } finally {
      s.isPicking = false;
    }
    if (x == null || !mounted) return;
    final ui.Image photo;
    try {
      final codec = await ui.instantiateImageCodec(await x.readAsBytes());
      photo = (await codec.getNextFrame()).image;
    } catch (_) {
      if (mounted) toast(context, 'That picture could not be opened.');
      return;
    }
    if (!mounted) return;
    final cut = await Navigator.of(context).push<Uint8List>(GrowRoute(color: Look.of(context).raised, builder: (_) => CutPage(photo)));
    if (cut == null) return;
    final face = await openFace(cut);
    if (mounted && face != null) {
      setState(() {
        _picture = cut;
        _face = face;
      });
    }
  }

  void _choose() => showModalBottomSheet<void>(
    context: context,
    builder: (sheet) {
      Widget row(IconData icon, String text, VoidCallback then) => ListTile(
        leading: Icon(icon),
        title: Text(text),
        onTap: () {
          Navigator.pop(sheet);
          then();
        },
      );
      return SafeArea(
        left: false,
        right: false,
        minimum: const EdgeInsets.symmetric(vertical: 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            row(Icons.photo_library_outlined, 'Choose a photo', () => _pick(ImageSource.gallery)),
            row(Icons.photo_camera_outlined, 'Take a photo', () => _pick(ImageSource.camera)),
            if (_picture != null)
              row(Icons.delete_outline, 'Remove the picture', () {
                setState(() => _picture = _face = null);
              }),
          ],
        ),
      );
    },
  );

  Future<void> _save() async {
    final bio = _bio.text.replaceAll(RegExp(r'\s+'), ' ').trim();
    final me = widget.store.me;
    if (bio != me.bio || _picture != me.picture) {
      setState(() => _busy = true);
      try {
        await widget.store.setProfile(bio, _picture);
      } on MeshException catch (e) {
        if (mounted) {
          setState(() => _busy = false);
          toast(context, explain(e.code));
        }
        return;
      }
    }
    if (mounted) widget.onDone();
  }

  @override
  Widget build(BuildContext context) {
    final l = Look.of(context);
    final name = widget.store.status?.name ?? '';
    return Column(
      children: [
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(24, 8, 24, 16),
            children: [
              if (widget.title != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 20),
                  child: Text(
                    widget.title!,
                    textAlign: TextAlign.center,
                    style: const TextStyle(fontSize: 32, height: 1.12, fontWeight: FontWeight.w800),
                  ),
                ),
              Center(
                child: Press(
                  onTap: _choose,
                  label: _picture == null ? 'Add a picture' : 'Change your picture',
                  child: SizedBox.square(
                    dimension: 210,
                    child: Stack(
                      children: [
                        PopIn(
                          key: ValueKey(_face),
                          scale: .8,
                          child: Avatar(name.isEmpty ? '?' : name, seed: 0, size: 210, picture: _face),
                        ),
                        Align(
                          alignment: Alignment.bottomRight,
                          child: Morph(
                            const Petal(6, .1),
                            color: l.text,
                            size: 64,
                            child: Icon(_picture == null ? Icons.add_a_photo_outlined : Icons.edit_outlined, color: l.page, size: 27),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              if (name.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 14),
                  child: Text(
                    name,
                    textAlign: TextAlign.center,
                    style: const TextStyle(fontSize: 27, height: 1.15, fontWeight: FontWeight.w800),
                  ),
                ),
              const SizedBox(height: 18),
              TextField(
                controller: _bio,
                minLines: 2,
                maxLines: 4,
                maxLength: 120,
                inputFormatters: [
                  // An emoji can take many bytes.
                  TextInputFormatter.withFunction((was, now) => utf8.encode(now.text).length > MeshProfilePart.maxBioBytes ? was : now),
                ],
                textCapitalization: TextCapitalization.sentences,
                style: const TextStyle(fontSize: 18, height: 1.35),
                decoration: const InputDecoration(hintText: 'A line about you'),
              ),
              const SizedBox(height: 6),
              Text(
                'Only people you’ve added see these. Strangers nearby don’t, and nor does any server.',
                textAlign: TextAlign.center,
                style: TextStyle(color: l.faint, fontSize: 16, height: 1.35),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 6, 24, 18),
          child: SizedBox(
            width: double.infinity,
            child: FilledButton(onPressed: _busy ? null : _save, child: const Text('Save')),
          ),
        ),
      ],
    );
  }
}

class ProfilePage extends StatelessWidget {
  const ProfilePage(this.store, {super.key});
  final ChatStore store;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Your profile')),
    body: SafeArea(child: ProfileEditor(store, onDone: () => Navigator.pop(context))),
  );
}

/// Moves and zooms a photo inside the shape, and gives back a small JPEG.
class CutPage extends StatefulWidget {
  const CutPage(this.photo, {super.key});
  final ui.Image photo;

  @override
  State<CutPage> createState() => _CutPageState();
}

class _CutPageState extends State<CutPage> {
  final _seen = GlobalKey();
  TransformationController? _at;

  @override
  void dispose() {
    _at?.dispose();
    super.dispose();
  }

  Future<void> _use() async {
    final box = _seen.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    // Its size is rounded up.
    final i = await box.toImage(pixelRatio: (faceSize - .01) / box.size.width);
    final cut = await cutFace(i);
    if (!mounted) return;
    cut == null ? toast(context, 'That picture could not be made small enough.') : Navigator.pop(context, cut);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Move and zoom')),
    body: SafeArea(
      child: Column(
        children: [
          Expanded(
            child: LayoutBuilder(
              builder: (context, c) {
                final side = (min(c.maxWidth, c.maxHeight) - 40).floorToDouble();
                final p = widget.photo;
                final grow = side / min(p.width, p.height);
                final w = p.width * grow, h = p.height * grow;
                // Starts in the middle.
                _at ??= TransformationController(Matrix4.translationValues((side - w) / 2, (side - h) / 2, 0));
                return Center(
                  child: InShape(
                    unchecked,
                    child: SizedBox.square(
                      dimension: side,
                      child: RepaintBoundary(
                        key: _seen,
                        child: ColoredBox(
                          color: const Color(0xFFFFFFFF),
                          child: InteractiveViewer(
                            transformationController: _at,
                            constrained: false,
                            minScale: 1,
                            maxScale: 6,
                            child: RawImage(image: p, width: w, height: h, fit: BoxFit.fill, filterQuality: FilterQuality.medium),
                          ),
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 6, 24, 18),
            child: SizedBox(
              width: double.infinity,
              child: FilledButton(onPressed: _use, child: const Text('Use this')),
            ),
          ),
        ],
      ),
    ),
  );
}
