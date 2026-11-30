<?php

declare(strict_types=1);

use PHPUnit\Framework\TestCase;

/**
 * NF1: a control that shows an error message also carries aria-invalid. The WDS
 * port group of the mission settings passed a literal empty error to its
 * attributes while the message under it was rendered, so the marked state never
 * reached the control.
 *
 * Derived from the sources: every form/field pair with form_error_html() in a
 * file is looked up among the form_control_attrs() calls of the same file.
 */
final class FormErrorAttributeContractTest extends TestCase
{
    public function testNoControlWithAnErrorMessageSuppressesItsErrorState(): void
    {
        $root = dirname(__DIR__, 2);
        $pairs = 0;
        $offenders = [];
        foreach (['lib', 'portal'] as $directory) {
            $files = new RecursiveIteratorIterator(new RecursiveDirectoryIterator($root . '/' . $directory, FilesystemIterator::SKIP_DOTS));
            foreach ($files as $file) {
                if (!$file instanceof SplFileInfo || $file->getExtension() !== 'php') {
                    continue;
                }
                $source = (string) file_get_contents($file->getPathname());
                preg_match_all('/form_error_html\(\'([a-z_]+)\', \'([a-z_]+)\'/', $source, $messages, PREG_SET_ORDER);
                foreach ($messages as [, $form, $field]) {
                    $pairs++;
                    if (preg_match(self::suppressed($form, $field), $source) === 1) {
                        $offenders[] = $file->getFilename() . ' ' . $form . '/' . $field;
                    }
                }
            }
        }

        self::assertGreaterThan(40, $pairs, 'the scan still finds the error messages');
        self::assertSame([], $offenders, 'these controls show a message without aria-invalid');
    }

    public function testTheScanRecognizesASuppressedErrorState(): void
    {
        $pattern = self::suppressed('update', 'wds_vlan');
        self::assertMatchesRegularExpression($pattern, "form_control_attrs('update', 'wds_vlan', null, [\$wdsHintId], '')");
        self::assertMatchesRegularExpression($pattern, "form_control_attrs('update', 'wds_vlan', \$scope, false, '') . x()");
        self::assertDoesNotMatchRegularExpression($pattern, "form_control_attrs('update', 'wds_vlan', null, [\$wdsHintId])");
        self::assertDoesNotMatchRegularExpression($pattern, "form_control_attrs('update', 'wds_vlan', null, false, \$error)");
    }

    /** A call of form_control_attrs() for this field whose last argument is the literal ''. */
    private static function suppressed(string $form, string $field): string
    {
        return '/form_control_attrs\(\'' . $form . '\', \'' . $field . '\'(?:[^()]|\((?:[^()]|\([^()]*\))*\))*, \'\'\)/';
    }
}
