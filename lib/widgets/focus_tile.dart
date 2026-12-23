import 'package:flutter/material.dart';
import '../theme/app_theme.dart';

class FocusTile extends StatefulWidget {
  const FocusTile({super.key, required this.child, required this.onTap});
  final Widget child;
  final VoidCallback? onTap;
  @override
  State<FocusTile> createState() => _FocusTileState();
}

class _FocusTileState extends State<FocusTile> {
  bool hover = false, focus = false;
  @override
  Widget build(BuildContext context) => InkWell(
    borderRadius: BorderRadius.circular(14),
    onTap: widget.onTap,
    onHover: (v) => setState(() => hover = v),
    onFocusChange: (v) {
      setState(() => focus = v);
      if (v) {
        Scrollable.ensureVisible(
          context,
          alignment: .45,
          duration: const Duration(milliseconds: 170),
        );
      }
    },
    child: AnimatedContainer(
      duration: const Duration(milliseconds: 130),
      foregroundDecoration: BoxDecoration(
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          width: focus ? 3 : 2,
          color: focus || hover ? AppColors.primary : Colors.transparent,
        ),
      ),
      child: widget.child,
    ),
  );
}
