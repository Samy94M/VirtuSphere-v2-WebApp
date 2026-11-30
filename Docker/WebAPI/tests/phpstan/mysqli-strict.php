<?php

declare(strict_types=1);

// PHPStan include: the mysqli types of this product. A PHP include instead of
// composer autoload-dev, because vendor/ is committed and a regenerated class
// map would be a second place to keep in step.

require_once __DIR__ . '/MysqliStrictReturnTypeExtension.php';
require_once __DIR__ . '/MysqliAffectedRowsTypeExtension.php';

return [
    'services' => [
        [
            'class' => VirtuSphere\PhpStan\MysqliStrictReturnTypeExtension::class,
            'arguments' => ['className' => mysqli::class],
            'tags' => ['phpstan.broker.dynamicMethodReturnTypeExtension'],
        ],
        [
            'class' => VirtuSphere\PhpStan\MysqliStrictReturnTypeExtension::class,
            'arguments' => ['className' => mysqli_stmt::class],
            'tags' => ['phpstan.broker.dynamicMethodReturnTypeExtension'],
        ],
        [
            'class' => VirtuSphere\PhpStan\MysqliStrictReturnTypeExtension::class,
            'arguments' => ['className' => mysqli_result::class],
            'tags' => ['phpstan.broker.dynamicMethodReturnTypeExtension'],
        ],
        [
            'class' => VirtuSphere\PhpStan\MysqliAffectedRowsTypeExtension::class,
            'tags' => ['phpstan.broker.expressionTypeResolverExtension'],
        ],
    ],
];
