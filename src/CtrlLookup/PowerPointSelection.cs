using System;
using System.Runtime.InteropServices;
using CtrlLookup.Core;
using Microsoft.CSharp.RuntimeBinder;

namespace CtrlLookup;

internal static class PowerPointSelection
{
    private const uint NativeObjectModel = unchecked((uint)-16); // OBJID_NATIVEOM
    private const int TextSelection = 3; // ppSelectionText
    private static readonly Guid DispatchInterface = new("00020400-0000-0000-C000-000000000046");

    [DllImport("oleacc.dll")]
    private static extern int AccessibleObjectFromWindow(nint window, uint objectId, in Guid iid,
        [MarshalAs(UnmanagedType.IDispatch)] out object? result);

    internal static SelectionSnapshot? Read(Probe probe)
    {
        // PowerPoint exposes its DocumentWindow on the slide editor's mdiClass window.
        var client = Native.FindWindowEx(probe.Source, 0, "MDIClient", null);
        if (client == 0) return null;
        var editor = Native.FindWindowEx(client, 0, "mdiClass", null);
        if (editor == 0 || !ContainsWindow(editor, Native.FocusedWindow(probe.Source))) return null;
        if (probe.Gesture == SelectionGesture.Mouse &&
            (!ContainsPoint(editor, probe.Start) || !ContainsPoint(editor, probe.End))) return null;

        object? window = null, selection = null, range = null, prefix = null;
        try
        {
            if (AccessibleObjectFromWindow(editor, NativeObjectModel, DispatchInterface, out window) != 0 ||
                window is null) return null;

            dynamic document = window;
            if ((int)document.Active == 0) return null;
            selection = document.Selection;
            if (selection is null || (int)((dynamic)selection).Type != TextSelection) return null;
            range = ((dynamic)selection).TextRange;
            if (range is null) return null;

            dynamic textRange = range;
            int length = textRange.Length;
            if (length <= 0) return null;

            float left = textRange.BoundLeft, top = textRange.BoundTop;
            float width = textRange.BoundWidth, height = textRange.BoundHeight;
            PixelRect[] bounds = [new(
                (int)document.PointsToScreenPixelsX(left), (int)document.PointsToScreenPixelsY(top),
                (int)document.PointsToScreenPixelsX(left + width), (int)document.PointsToScreenPixelsY(top + height))];
            if (bounds[0].IsEmpty || !SelectionBounds.Match(probe, bounds, requireBounds: true)) return null;

            if (length > PreviewText.MaximumLength + 1)
                prefix = textRange.Characters(1, PreviewText.MaximumLength + 1);
            string? text = ((dynamic)(prefix ?? range)).Text;
            if (string.IsNullOrWhiteSpace(text) || !ContainsWindow(editor, Native.FocusedWindow(probe.Source))) return null;
            return new(PreviewText.Limit(text), bounds, null);
        }
        catch (Exception ex) when (ex is COMException or RuntimeBinderException or InvalidCastException)
        {
            return null;
        }
        finally
        {
            Release(prefix);
            Release(range);
            Release(selection);
            Release(window);
        }
    }

    private static bool ContainsPoint(nint editor, PixelPoint point) =>
        ContainsWindow(editor, Native.WindowFromPoint(new(point.X, point.Y)));

    private static bool ContainsWindow(nint editor, nint window) => editor == window || Native.IsChild(editor, window);

    private static void Release(object? value)
    {
        if (value is not null && Marshal.IsComObject(value)) Marshal.ReleaseComObject(value);
    }
}
